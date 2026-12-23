// ReChordNetwork — On-demand & automatic lyric romanization (Android LyricsTranslation.romanize parity).
// Batches non-Latin lyric lines + background vocals with private-use delimiters, queries Google's
// lightweight transliteration endpoint (`dt=rm`), retimes word-synced bounds, and caches results
// in a two-level LRU (12 entries in memory + 2 MiB bounded disk cache under Caches).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import NaturalLanguage
import ReChordCore

public protocol LyricsRomanizing: Sendable {
    func romanize(
        trackId: String,
        lines: [LyricLine],
        targetLanguageTag: String
    ) async -> LyricsRomanizationResult

    func romanize(
        trackId: String,
        lines: [LyricLine],
        targetLanguageTag: String,
        allowNetwork: Bool
    ) async -> LyricsRomanizationResult
}

public extension LyricsRomanizing {
    func romanize(
        trackId: String,
        lines: [LyricLine],
        targetLanguageTag: String,
        allowNetwork: Bool
    ) async -> LyricsRomanizationResult {
        await romanize(trackId: trackId, lines: lines, targetLanguageTag: targetLanguageTag)
    }
}

public actor LyricsRomanizer: LyricsRomanizing {
    public static let shared = LyricsRomanizer()

    private static let endpointURLString = "https://translate.googleapis.com/translate_a/single"
    private static let cacheVersion = 3
    private static let cacheDirectoryName = "lyrics_romanization_v3"
    private static let maxCacheBytes: Int64 = 2 * 1024 * 1024
    private static let maxMemoryEntries = 12
    private static let maxBatchChars = 3_500
    private static let maxParallelRequests = 2

    private struct CachedRomanization: Codable, Sendable {
        let version: Int
        let sourceLanguage: String
        let targetLanguage: String
        let texts: [String]
    }

    struct TextSlot: Sendable, Equatable {
        let lineIndex: Int
        let background: Bool
        let text: String
        let sectionHeader: Bool
    }

    struct Batch: Sendable {
        let slots: [TextSlot]
        let payload: String
    }

    struct BatchAnswer: Sendable {
        let texts: [String]
        let sourceLanguage: String
        let sourceWeight: Int
    }

    private let session: URLSession
    private let cacheDirectory: URL?
    private var memoryOrder: [String] = []
    private var memoryEntries: [String: CachedRomanization] = [:]

    public init(session: URLSession? = nil, cacheDirectory: URL? = LyricsRomanizer.defaultCacheDirectory()) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 12
            config.httpAdditionalHeaders = [
                "User-Agent": "ReChord/1.7.1",
                "Accept": "application/json",
            ]
            self.session = URLSession(configuration: config)
        }
        self.cacheDirectory = cacheDirectory
    }

    public static func defaultCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(cacheDirectoryName, isDirectory: true)
    }

    public func romanize(
        trackId: String,
        lines: [LyricLine],
        targetLanguageTag: String
    ) async -> LyricsRomanizationResult {
        await romanize(trackId: trackId, lines: lines, targetLanguageTag: targetLanguageTag, allowNetwork: true)
    }

    public func romanize(
        trackId: String,
        lines: [LyricLine],
        targetLanguageTag: String,
        allowNetwork: Bool
    ) async -> LyricsRomanizationResult {
        guard !lines.isEmpty else { return .unavailable }
        let slots = Self.flatten(lines)
        guard !slots.isEmpty else { return .unavailable }
        guard Self.hasNonLatinLetters(slots.map(\.text)) else { return .alreadyRomanized }

        // Romanization always outputs Latin script; exclude `targetLanguageTag` from the cache key
        // just like Android so changing translation language never invalidates romanization cache.
        let key = Self.cacheKey(trackId: trackId, target: "romanize", slots: slots)
        if let cached = memoryGet(key) ?? readDiskCache(key) {
            memoryPut(key, value: cached)
            if cached.version == Self.cacheVersion, cached.texts.count == slots.count {
                return .romanized(
                    lines: Self.rebuild(original: lines, slots: slots, transformed: cached.texts),
                    sourceLanguage: cached.sourceLanguage,
                    fromCache: true
                )
            }
        }

        guard allowNetwork else {
            return Self.romanizeOnDeviceFallback(original: lines, slots: slots)
        }

        let target = targetLanguageTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTarget = target.isEmpty ? "en" : target
        let batches = Self.makeBatches(slots)

        var answers: [BatchAnswer?] = []
        answers.reserveCapacity(batches.count)
        var offset = 0
        while offset < batches.count {
            if Task.isCancelled { return .unavailable }
            let end = min(batches.count, offset + Self.maxParallelRequests)
            let chunk = Array(batches[offset..<end])
            let chunkResults = await withTaskGroup(of: (Int, BatchAnswer?).self) { group in
                for (localIdx, batch) in chunk.enumerated() {
                    group.addTask { [self] in
                        let ans = await self.requestRomanizationBatch(batch, target: effectiveTarget)
                        return (localIdx, ans)
                    }
                }
                var ordered = Array<BatchAnswer?>(repeating: nil, count: chunk.count)
                for await (localIdx, ans) in group {
                    ordered[localIdx] = ans
                }
                return ordered
            }
            answers.append(contentsOf: chunkResults)
            offset = end
        }

        if Task.isCancelled {
            return .unavailable
        }
        if answers.contains(where: { $0 == nil }) {
            return Self.romanizeOnDeviceFallback(original: lines, slots: slots)
        }
        let complete = answers.compactMap { $0 }

        var weightsByLang: [String: Int] = [:]
        for item in complete {
            let lang = Self.canonicalLanguage(item.sourceLanguage)
            weightsByLang[lang, default: 0] += item.sourceWeight
        }
        let source = weightsByLang.max(by: { $0.value < $1.value })?.key ?? ""
        let romanized = complete.flatMap(\.texts)
        guard !source.isEmpty, romanized.count == slots.count else {
            return Self.romanizeOnDeviceFallback(original: lines, slots: slots)
        }

        let totalChars = slots.reduce(0) { $0 + $1.text.count }
        if Self.unchangedWeight(slots: slots, transformed: romanized) == totalChars {
            // Non-Latin input reached this point, so an unchanged online response means
            // unsupported/failed online romanization — fall back to Apple's on-device engine.
            return Self.romanizeOnDeviceFallback(original: lines, slots: slots)
        }

        let entry = CachedRomanization(
            version: Self.cacheVersion,
            sourceLanguage: source,
            targetLanguage: "Latn",
            texts: romanized
        )
        memoryPut(key, value: entry)
        writeDiskCache(key, value: entry)

        return .romanized(
            lines: Self.rebuild(original: lines, slots: slots, transformed: romanized),
            sourceLanguage: source,
            fromCache: false
        )
    }

    // MARK: - Network Request & Response Parsing

    private func requestRomanizationBatch(_ batch: Batch, target: String) async -> BatchAnswer? {
        guard let url = URL(string: Self.endpointURLString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("ReChord/1.7.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let fields: [(String, String)] = [
            ("client", "dict-chrome-ex"),
            ("sl", "auto"),
            ("tl", target),
            ("dt", "rm"),
            ("q", batch.payload),
        ]
        let bodyString = fields
            .map { "\(Self.formURLEncoded($0.0))=\(Self.formURLEncoded($0.1))" }
            .joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode)
        else {
            return nil
        }

        return Self.parseRomanizationResponse(data: data, expectedCount: batch.slots.count, payloadLength: batch.payload.count)
    }

    nonisolated static func parseRomanizationResponse(
        data: Data,
        expectedCount: Int,
        payloadLength: Int
    ) -> BatchAnswer? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count >= 3,
              let segments = root[0] as? [Any]
        else {
            return nil
        }

        var romanizedBody = ""
        for seg in segments {
            if let arr = seg as? [Any], arr.count > 3, let piece = arr[3] as? String {
                romanizedBody.append(piece)
            }
        }
        let source = (root[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = splitMarked(romanizedBody)
        guard !source.isEmpty,
              parts.count == expectedCount,
              !parts.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else {
            return nil
        }
        return BatchAnswer(texts: parts, sourceLanguage: source, sourceWeight: payloadLength)
    }

    // MARK: - Native On-Device Fallback (CFStringTokenizer Japanese Romaji + CFStringTransform)

    nonisolated static func romanizeOnDeviceFallback(
        original: [LyricLine],
        slots: [TextSlot]
    ) -> LyricsRomanizationResult {
        guard !slots.isEmpty else { return .unavailable }
        let combined = slots.map(\.text).joined(separator: "\n")
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(combined)
        let dominant = recognizer.dominantLanguage
        let songHasKana = combined.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        let songIsJapanese = songHasKana || dominant == .japanese

        let transformed = slots.map { slot in
            transliterateOnDevice(slot.text, isJapaneseSong: songIsJapanese)
        }
        let totalChars = slots.reduce(0) { $0 + $1.text.count }
        guard unchangedWeight(slots: slots, transformed: transformed) < totalChars else {
            return .unavailable
        }

        let sourceLang: String
        if songIsJapanese {
            sourceLang = "ja"
        } else if let raw = dominant?.rawValue, !raw.isEmpty {
            sourceLang = canonicalLanguage(raw)
        } else {
            sourceLang = "und"
        }
        return .romanized(
            lines: rebuild(original: original, slots: slots, transformed: transformed),
            sourceLanguage: sourceLang,
            fromCache: false
        )
    }

    public nonisolated static func transliterateOnDevice(_ text: String, isJapaneseSong: Bool) -> String {
        guard hasNonLatinLetters([text]) else { return text }

        if isJapaneseSong {
            let ns = text as NSString
            let cfText = text as CFString
            let range = CFRange(location: 0, length: CFStringGetLength(cfText))
            let locale = Locale(identifier: "ja") as CFLocale
            guard let tokenizer = CFStringTokenizerCreate(
                kCFAllocatorDefault,
                cfText,
                range,
                kCFStringTokenizerUnitWord,
                locale
            ) else {
                return fallbackCFTransform(text)
            }

            var out = ""
            var prevEnd = 0
            var prevWasWord = false

            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                let tokRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if tokRange.location > prevEnd {
                    let gap = ns.substring(with: NSRange(location: prevEnd, length: tokRange.location - prevEnd))
                    out.append(gap)
                    prevWasWord = false
                }
                let rawToken = ns.substring(with: NSRange(location: tokRange.location, length: tokRange.length))
                let piece: String
                if hasNonLatinLetters([rawToken]),
                   let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                       tokenizer,
                       kCFStringTokenizerAttributeLatinTranscription
                   ) as? String,
                   !latin.isEmpty {
                    piece = stripCombiningMarks(latin)
                } else {
                    piece = rawToken
                }
                if prevWasWord && !out.hasSuffix(" ") && !piece.hasPrefix(" ") {
                    out.append(" ")
                }
                out.append(piece)
                prevWasWord = true
                prevEnd = tokRange.location + tokRange.length
            }
            if prevEnd < ns.length {
                out.append(ns.substring(from: prevEnd))
            }
            let collapsed = out
                .replacingOccurrences(of: "  ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return collapsed.isEmpty ? text : collapsed
        }

        return fallbackCFTransform(text)
    }

    private nonisolated static func fallbackCFTransform(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let result = (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? text : result
    }

    private nonisolated static func stripCombiningMarks(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        return mutable as String
    }

    // MARK: - Pure Text, Batching & Rebuilding Helpers (Android Parity)

    public nonisolated static func isSectionHeader(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && (3...60).contains(trimmed.count)
    }

    public nonisolated static func hasNonLatinLetters(_ texts: [String]) -> Bool {
        for text in texts {
            for scalar in text.unicodeScalars {
                guard isLetterScalar(scalar) else { continue }
                if !isLatinLetterScalar(scalar) {
                    return true
                }
            }
        }
        return false
    }

    /// Splits a delimiter-joined response back into one trimmed string per sent slot.
    /// Matches Android `Regex("\\uE000[^\\uE000\\uE001]*[\\uE000\\uE001]")`, including
    /// Chinese responses where the closing U+E001 turns into a second U+E000.
    public nonisolated static func splitMarked(_ body: String) -> [String] {
        let scalars = Array(body.unicodeScalars)
        let open: UnicodeScalar = "\u{E000}"
        let close: UnicodeScalar = "\u{E001}"
        var parts: [String] = []
        var segmentStart = 0
        var i = 0

        while i < scalars.count {
            if scalars[i] == open {
                var j = i + 1
                while j < scalars.count && scalars[j] != open && scalars[j] != close {
                    j += 1
                }
                if j < scalars.count && (scalars[j] == open || scalars[j] == close) {
                    let slice = String(String.UnicodeScalarView(scalars[segmentStart..<i]))
                    parts.append(slice.trimmingCharacters(in: .whitespacesAndNewlines))
                    i = j + 1
                    segmentStart = i
                    continue
                }
            }
            i += 1
        }
        let tail = String(String.UnicodeScalarView(scalars[segmentStart..<scalars.count]))
        parts.append(tail.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    nonisolated static func flatten(_ lines: [LyricLine]) -> [TextSlot] {
        var slots: [TextSlot] = []
        slots.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let header = isSectionHeader(line.text)
                let slotText: String
                if header {
                    slotText = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    slotText = line.text
                }
                if !slotText.isEmpty {
                    slots.append(TextSlot(lineIndex: index, background: false, text: slotText, sectionHeader: header))
                }
            }
            if let bg = line.background, !bg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                slots.append(TextSlot(lineIndex: index, background: true, text: bg.text, sectionHeader: false))
            }
        }
        return slots
    }

    nonisolated static func makeBatches(_ slots: [TextSlot]) -> [Batch] {
        var result: [Batch] = []
        var current: [TextSlot] = []
        var length = 0

        func flush() {
            guard !current.isEmpty else { return }
            result.append(Batch(slots: current, payload: makePayload(current)))
            current = []
            length = 0
        }

        for slot in slots {
            let added = slot.text.count + (current.isEmpty ? 0 : 8)
            if !current.isEmpty && length + added > maxBatchChars {
                flush()
            }
            current.append(slot)
            length += added
        }
        flush()
        return result
    }

    nonisolated static func makePayload(_ slots: [TextSlot]) -> String {
        var out = ""
        for (index, slot) in slots.enumerated() {
            if index > 0 {
                out.append("\n")
                out.append(marker(index))
                out.append("\n")
            }
            out.append(slot.text)
        }
        return out
    }

    private nonisolated static func marker(_ index: Int) -> String {
        let padded = String(format: "%04d", index)
        return "\u{E000}\(padded)\u{E001}"
    }

    nonisolated static func rebuild(
        original: [LyricLine],
        slots: [TextSlot],
        transformed: [String]
    ) -> [LyricLine] {
        var byLine: [Int: [(TextSlot, String)]] = [:]
        for (slot, text) in zip(slots, transformed) {
            byLine[slot.lineIndex, default: []].append((slot, text))
        }
        return original.enumerated().map { index, line in
            let entries = byLine[index] ?? []
            let lead = entries.first { !$0.0.background }
            let backing = entries.first { $0.0.background }
            let leadText: String
            if let (slot, text) = lead {
                leadText = slot.sectionHeader ? "[\(text)]" : text
            } else {
                leadText = line.text
            }
            let rebuiltBg: LyricLine? = line.background.map { bg in
                let bgText = backing?.1 ?? bg.text
                return LyricLine(
                    id: bg.id,
                    timeMs: bg.timeMs,
                    text: bgText,
                    words: retimeWords(source: bg, transformed: bgText),
                    sungUntilMs: bg.sungUntilMs,
                    background: nil,
                    alignment: bg.alignment
                )
            }
            return LyricLine(
                id: line.id,
                timeMs: line.timeMs,
                text: leadText,
                words: retimeWords(source: line, transformed: leadText),
                sungUntilMs: line.sungUntilMs,
                background: rebuiltBg,
                alignment: line.alignment
            )
        }
    }

    /// Preserves the source vocal span as a single `LyricWord` when the original line was word-synced
    /// so `PosterExpressiveMath.timedWords` splits and sweeps the romanized words across the exact vocal span.
    public nonisolated static func retimeWords(source: LyricLine, transformed: String) -> [LyricWord] {
        guard let first = source.words.first, let last = source.words.last, !transformed.isEmpty else {
            return []
        }
        return [LyricWord(startMs: first.startMs, endMs: last.endMs, text: transformed)]
    }

    private nonisolated static func unchangedWeight(slots: [TextSlot], transformed: [String]) -> Int {
        var total = 0
        for (slot, text) in zip(slots, transformed) {
            if comparable(slot.text) == comparable(text) {
                total += slot.text.count
            }
        }
        return total
    }

    private nonisolated static func comparable(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private nonisolated static func canonicalLanguage(_ tag: String) -> String {
        let normalized = tag.replacingOccurrences(of: "_", with: "-")
        let base = normalized.split(separator: "-").first.map(String.init)?.lowercased() ?? ""
        switch base {
        case "iw": return "he"
        case "in": return "id"
        case "ji": return "yi"
        default: return base
        }
    }

    private nonisolated static func cacheKey(trackId: String, target: String, slots: [TextSlot]) -> String {
        var raw = "\(trackId)\u{0000}\(target)"
        for slot in slots {
            raw.append("\u{0000}")
            raw.append(slot.text)
        }
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func formURLEncoded(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private nonisolated static func isLetterScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    private nonisolated static func isLatinLetterScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        switch v {
        case 0x0041...0x005A,
             0x0061...0x007A,
             0x00AA,
             0x00BA,
             0x00C0...0x00D6,
             0x00D8...0x00F6,
             0x00F8...0x02AF,
             0x1D00...0x1D25,
             0x1D2C...0x1D5C,
             0x1D62...0x1D65,
             0x1D6B...0x1D77,
             0x1D79...0x1DBE,
             0x1E00...0x1EFF,
             0x2071,
             0x207F,
             0x2090...0x209C,
             0x212A...0x212B,
             0x2132,
             0x214E,
             0x2C60...0x2C7F,
             0xA720...0xA7FF,
             0xAB30...0xAB6F,
             0xFB00...0xFB06,
             0xFF21...0xFF3A,
             0xFF41...0xFF5A,
             0x10780...0x107BF,
             0x1DF00...0x1DFFF:
            return true
        default:
            return false
        }
    }

    // MARK: - Two-Level Bounded LRU Cache (12 in-memory + 2 MiB on disk)

    private func memoryGet(_ key: String) -> CachedRomanization? {
        guard let value = memoryEntries[key] else { return nil }
        if let idx = memoryOrder.firstIndex(of: key) {
            memoryOrder.remove(at: idx)
        }
        memoryOrder.append(key)
        return value
    }

    private func memoryPut(_ key: String, value: CachedRomanization) {
        memoryEntries[key] = value
        if let idx = memoryOrder.firstIndex(of: key) {
            memoryOrder.remove(at: idx)
        }
        memoryOrder.append(key)
        while memoryOrder.count > Self.maxMemoryEntries {
            let evicted = memoryOrder.removeFirst()
            memoryEntries.removeValue(forKey: evicted)
        }
    }

    private func readDiskCache(_ key: String) -> CachedRomanization? {
        guard let dir = cacheDirectory else { return nil }
        let file = dir.appendingPathComponent("\(key).json")
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(CachedRomanization.self, from: data),
              decoded.version == Self.cacheVersion
        else {
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return decoded
    }

    private func writeDiskCache(_ key: String, value: CachedRomanization) {
        guard let dir = cacheDirectory else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let file = dir.appendingPathComponent("\(key).json")
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: .atomic)
        trimDiskCache(dir)
    }

    private func trimDiskCache(_ directory: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let entries: [(url: URL, date: Date, size: Int64)] = urls.compactMap { url in
            guard url.pathExtension == "json",
                  let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            else { return nil }
            return (url, vals.contentModificationDate ?? .distantPast, Int64(vals.fileSize ?? 0))
        }.sorted { $0.date > $1.date }

        var kept: Int64 = 0
        for item in entries {
            kept += item.size
            if kept > Self.maxCacheBytes {
                try? fm.removeItem(at: item.url)
            }
        }
    }
}
