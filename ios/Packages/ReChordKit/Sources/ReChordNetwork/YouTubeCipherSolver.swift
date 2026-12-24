// ReChordNetwork — Sandboxed JavaScriptCore solver for YouTube signatureCipher & n-parameter throttling.
// Fetches YouTube player base.js cookie-free (<= 4 MB cap, singleflight + TTL cache), evaluates decipher
// transforms inside an isolated JSContext with zero native bridges, and strictly validates `.googlevideo.com`.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import JavaScriptCore
import OSLog

/// Parsed YouTube `signatureCipher` / `cipher` query payload.
public struct YouTubeCipherPayload: Sendable, Equatable {
    public let url: URL
    public let sp: String
    public let s: String

    public init(url: URL, sp: String, s: String) {
        self.url = url
        self.sp = sp
        self.s = s
    }
}

/// Actor-isolated solver for YouTube's `signatureCipher` and `n`-parameter JS transforms.
/// Used strictly as a fallback when direct InnerTube client profiles cannot deliver a verified stream.
public actor YouTubeCipherSolver {
    public static let shared = YouTubeCipherSolver()

    private static let logger = Logger(subsystem: "com.rechord.app", category: "YouTubeCipherSolver")
    private static let maxBaseJsBytes = 4 * 1024 * 1024 // 4 MiB hard cap
    private static let cacheTTL: TimeInterval = 6 * 60 * 60 // 6 hours
    private static let watchShellURL = URL(string: "https://www.youtube.com/iframe_api")!
    private static let musicShellURL = URL(string: "https://music.youtube.com/")!

    private struct CachedPlayerScript: Sendable {
        let scriptURL: String
        let signatureTimestamp: Int?
        let source: String
        let fetchedAt: Date
    }

    private struct InFlightFetch {
        let id: UUID
        let generation: Int
        let task: Task<CachedPlayerScript?, Never>
    }

    private let session: URLSession
    private var cachedScript: CachedPlayerScript?
    private var inFlightFetch: InFlightFetch?
    private var cacheGeneration: Int = 0

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 12
            cfg.timeoutIntervalForResource = 20
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.httpCookieAcceptPolicy = .never
            cfg.urlCache = nil
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Clears any cached `base.js` script and cancels any stale in-flight fetch.
    public func invalidateCache() {
        cacheGeneration &+= 1
        cachedScript = nil
        inFlightFetch?.task.cancel()
        inFlightFetch = nil
    }

    /// Returns the active player `signatureTimestamp` (`sts`) for cipher-fallback `/player` requests.
    public func signatureTimestamp() async -> Int? {
        guard let script = await loadPlayerScript() else { return nil }
        return script.signatureTimestamp
    }

    /// Deciphers a YouTube `signatureCipher` or `cipher` format field and also transforms `n=` if present.
    public func resolveCipherFormat(_ rawCipher: String) async -> URL? {
        guard let payload = Self.parseSignatureCipher(rawCipher) else { return nil }
        guard let script = await loadPlayerScript() else { return nil }
        return Self.applySolvedCipher(to: payload, script: script.source)
    }

    /// Transforms the `n=` anti-throttling query parameter on a direct `googlevideo.com` URL if present.
    public func transformNIfNeeded(url: URL) async -> URL? {
        guard Self.isAllowedStreamURL(url) else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.queryItems?.contains(where: { $0.name == "n" && !($0.value ?? "").isEmpty }) == true else {
            return url
        }
        guard let script = await loadPlayerScript() else { return nil }
        return Self.applyNTransform(to: url, script: script.source)
    }

    // MARK: - Pure Static Helpers (Deterministic & Unit-Testable)

    /// Strict SSRF guard: only HTTPS URLs hosted on `*.googlevideo.com` are permitted.
    public static func isAllowedStreamURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
    }

    /// Parses a YouTube `signatureCipher` / `cipher` query-encoded string (`url=...&sp=sig&s=...`).
    public static func parseSignatureCipher(_ raw: String) -> YouTubeCipherPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents()
        comps.percentEncodedQuery = trimmed
        guard let items = comps.queryItems else { return nil }
        var rawURL: String?
        var sp = "signature"
        var s: String?
        for item in items {
            switch item.name {
            case "url":
                rawURL = item.value
            case "sp":
                if let val = item.value, !val.isEmpty { sp = val }
            case "s":
                s = item.value
            default:
                break
            }
        }
        guard let rawURL, let url = URL(string: rawURL), isAllowedStreamURL(url),
              let s, !s.isEmpty else {
            return nil
        }
        return YouTubeCipherPayload(url: url, sp: sp, s: s)
    }

    /// Extracts `signatureTimestamp` (`sts`) from YouTube's player `base.js`.
    public static func extractSignatureTimestamp(from script: String) -> Int? {
        let patterns = [
            #"signatureTimestamp\s*:\s*(\d{4,7})"#,
            #""sts"\s*:\s*(\d{4,7})"#
        ]
        for pattern in patterns {
            if let capture = firstRegexGroup(pattern: pattern, in: script),
               let value = Int(capture) {
                return value
            }
        }
        return nil
    }

    /// Extracts a relative `/s/player/.../base.js` path from YouTube HTML or `iframe_api` shell.
    public static func extractBaseJsPath(from html: String) -> String? {
        let patterns = [
            #"\"jsUrl\"\s*:\s*\"(\/s\/player\/[A-Za-z0-9_./-]+base\.js)\""#,
            #"(\/s\/player\/[A-Za-z0-9_-]+\/player_ias\.vflset\/[A-Za-z0-9_.-]+\/base\.js)"#,
            #"(\/s\/player\/[A-Za-z0-9_-]+\/[A-Za-z0-9_./-]*base\.js)"#
        ]
        for pattern in patterns {
            if let path = firstRegexGroup(pattern: pattern, in: html),
               path.hasPrefix("/s/player/"),
               path.hasSuffix("base.js"),
               !path.contains("..") {
                return path
            }
        }
        return nil
    }

    /// Applies both signature deciphering and optional `n`-parameter transformation to a parsed cipher payload.
    public static func applySolvedCipher(to payload: YouTubeCipherPayload, script: String) -> URL? {
        guard isAllowedStreamURL(payload.url) else { return nil }
        guard let deciphered = decipherSignature(payload.s, script: script), !deciphered.isEmpty else {
            return nil
        }
        guard var comps = URLComponents(url: payload.url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = comps.queryItems ?? []
        items.removeAll { $0.name == payload.sp }
        items.append(URLQueryItem(name: payload.sp, value: deciphered))
        if let nIndex = items.firstIndex(where: { $0.name == "n" }),
           let rawN = items[nIndex].value, !rawN.isEmpty,
           let transformedN = transformNParameter(rawN, script: script),
           !transformedN.isEmpty {
            items[nIndex] = URLQueryItem(name: "n", value: transformedN)
        }
        comps.queryItems = items
        guard let resultURL = comps.url, isAllowedStreamURL(resultURL) else {
            return nil
        }
        return resultURL
    }

    /// Applies `n`-parameter transformation to a direct stream URL without mutating any other parameters.
    public static func applyNTransform(to url: URL, script: String) -> URL? {
        guard isAllowedStreamURL(url) else { return nil }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var items = comps.queryItems,
              let nIndex = items.firstIndex(where: { $0.name == "n" }),
              let rawN = items[nIndex].value, !rawN.isEmpty else {
            return nil
        }
        guard let transformedN = transformNParameter(rawN, script: script), !transformedN.isEmpty else {
            return nil
        }
        items[nIndex] = URLQueryItem(name: "n", value: transformedN)
        comps.queryItems = items
        guard let resultURL = comps.url, isAllowedStreamURL(resultURL) else {
            return nil
        }
        return resultURL
    }

    /// Extracts and executes the YouTube signature decipher function inside an isolated `JSContext`.
    public static func decipherSignature(_ signature: String, script: String) -> String? {
        guard !signature.isEmpty, !script.isEmpty else { return nil }
        guard let fnName = extractSigFunctionName(from: script) else { return nil }
        guard let fnDecl = extractFunctionDeclaration(named: fnName, in: script) else { return nil }

        var preamble = ""
        if let helperName = extractHelperObjectName(from: fnDecl),
           let helperDecl = extractObjectDeclaration(named: helperName, in: script) {
            preamble = helperDecl + ";\n"
        }

        let evalSource = """
        (function() {
            \(preamble)
            \(fnDecl);
            return \(fnName)(\(jsStringLiteral(signature)));
        })();
        """
        return evaluateIsolatedString(evalSource)
    }

    /// Extracts and executes the YouTube `n`-parameter transform function inside an isolated `JSContext`.
    public static func transformNParameter(_ nValue: String, script: String) -> String? {
        guard !nValue.isEmpty, !script.isEmpty else { return nil }
        guard let fnName = extractNFunctionName(from: script) else { return nil }
        guard let fnDecl = extractFunctionDeclaration(named: fnName, in: script) else { return nil }

        let evalSource = """
        (function() {
            \(fnDecl);
            return \(fnName)(\(jsStringLiteral(nValue)));
        })();
        """
        guard let result = evaluateIsolatedString(evalSource),
              !result.isEmpty,
              !result.hasPrefix("enhanced_except_") else {
            return nil
        }
        return result
    }

    // MARK: - Player Script Fetch (Singleflight + TTL Cache)

    private func loadPlayerScript() async -> CachedPlayerScript? {
        if let cached = cachedScript, Date().timeIntervalSince(cached.fetchedAt) < Self.cacheTTL {
            return cached
        }
        if let existing = inFlightFetch, existing.generation == cacheGeneration {
            return await existing.task.value
        }

        let sessionRef = session
        let fetchId = UUID()
        let gen = cacheGeneration
        let task = Task<CachedPlayerScript?, Never> { [weak self] in
            let fetched = await Self.fetchLatestPlayerScript(using: sessionRef)
            if let self {
                await self.finishInFlightFetch(id: fetchId, generation: gen, script: fetched)
            }
            return fetched
        }
        inFlightFetch = InFlightFetch(id: fetchId, generation: gen, task: task)
        return await task.value
    }

    private func finishInFlightFetch(id: UUID, generation: Int, script: CachedPlayerScript?) {
        if inFlightFetch?.id == id {
            inFlightFetch = nil
        }
        if let script, generation == cacheGeneration {
            cachedScript = script
        }
    }

    private static func readBoundedData(
        request: URLRequest,
        session: URLSession,
        maxBytes: Int
    ) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            if http.expectedContentLength > Int64(maxBytes) {
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
            }
            for try await byte in bytes {
                if Task.isCancelled || data.count >= maxBytes {
                    return nil
                }
                data.append(byte)
            }
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    private static func fetchLatestPlayerScript(using session: URLSession) async -> CachedPlayerScript? {
        let shellURLs = [musicShellURL, watchShellURL]
        var baseJsPath: String?
        for shellURL in shellURLs {
            guard !Task.isCancelled else { return nil }
            var req = URLRequest(url: shellURL)
            req.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            guard let data = await readBoundedData(request: req, session: session, maxBytes: maxBaseJsBytes),
                  let html = String(data: data, encoding: .utf8) else {
                continue
            }
            if let path = extractBaseJsPath(from: html) {
                baseJsPath = path
                break
            }
        }
        guard let baseJsPath,
              let scriptURL = URL(string: "https://www.youtube.com\(baseJsPath)"),
              scriptURL.host?.lowercased() == "www.youtube.com" else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        var jsReq = URLRequest(url: scriptURL)
        jsReq.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        guard let jsData = await readBoundedData(request: jsReq, session: session, maxBytes: maxBaseJsBytes),
              let source = String(data: jsData, encoding: .utf8) else {
            return nil
        }
        let sts = extractSignatureTimestamp(from: source)
        logger.debug("Loaded YouTube base.js (\(jsData.count) bytes, sts=\(sts ?? -1, privacy: .public))")
        return CachedPlayerScript(
            scriptURL: scriptURL.absoluteString,
            signatureTimestamp: sts,
            source: source,
            fetchedAt: Date()
        )
    }

    // MARK: - Isolated JS Extraction & Evaluation

    private static func evaluateIsolatedString(_ script: String) -> String? {
        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            return nil
        }
        var didThrow = false
        context.exceptionHandler = { _, _ in
            didThrow = true
        }
        guard let value = context.evaluateScript(script),
              !didThrow,
              !value.isUndefined,
              !value.isNull,
              value.isString else {
            return nil
        }
        return value.toString()
    }

    private static func extractSigFunctionName(from script: String) -> String? {
        let patterns = [
            #"\b[a-zA-Z0-9_$]+\s*&&\s*\([a-zA-Z0-9_$]+\s*=\s*([a-zA-Z0-9_$]+)\(decodeURIComponent\([a-zA-Z0-9_$]+\)\)"#,
            #"\.set\([^,]+,\s*encodeURIComponent\(([a-zA-Z0-9_$]+)\("#,
            #"([a-zA-Z0-9_$]+)\s*=\s*function\([a-zA-Z0-9_$]+\)\s*\{\s*[a-zA-Z0-9_$]+\s*=\s*[a-zA-Z0-9_$]+\.split\(\"\"\)"#,
            #"function\s+([a-zA-Z0-9_$]+)\([a-zA-Z0-9_$]+\)\s*\{\s*[a-zA-Z0-9_$]+\s*=\s*[a-zA-Z0-9_$]+\.split\(\"\"\)"#
        ]
        for pattern in patterns {
            if let name = firstRegexGroup(pattern: pattern, in: script), isValidJSIdentifier(name) {
                return name
            }
        }
        return nil
    }

    private static func extractNFunctionName(from script: String) -> String? {
        // Handle YouTube's array-indirected form first: .get("n"))&&(b=arr[0](b) with var arr=[realFn]
        if let arrRef = firstRegexGroup(
            pattern: #"\.get\("n"\)\)\s*&&\s*\([a-zA-Z0-9_$]+\s*=\s*([a-zA-Z0-9_$]+)\[\d+\]\("#,
            in: script
        ), isValidJSIdentifier(arrRef) {
            let escaped = NSRegularExpression.escapedPattern(for: arrRef)
            if let resolved = firstRegexGroup(
                pattern: #"(?:var\s+|let\s+|const\s+)?"# + escaped + #"\s*=\s*\[\s*([a-zA-Z0-9_$]+)\s*\]"#,
                in: script
            ), isValidJSIdentifier(resolved) {
                return resolved
            }
        }

        let patterns = [
            #"\.get\("n"\)\)\s*&&\s*\([a-zA-Z0-9_$]+\s*=\s*([a-zA-Z0-9_$]+)\("#,
            #"var\s+([a-zA-Z0-9_$]+)\s*=\s*function\([a-zA-Z0-9_$]+\)\s*\{[^\}]{0,4000}enhanced_except_"#,
            #"([a-zA-Z0-9_$]+)\s*=\s*function\([a-zA-Z0-9_$]+\)\s*\{[^\}]{0,4000}enhanced_except_"#,
            #"function\s+([a-zA-Z0-9_$]+)\([a-zA-Z0-9_$]+\)\s*\{[^\}]{0,4000}enhanced_except_"#
        ]
        for pattern in patterns {
            if let name = firstRegexGroup(pattern: pattern, in: script), isValidJSIdentifier(name) {
                return name
            }
        }
        return nil
    }

    private static func extractHelperObjectName(from functionBody: String) -> String? {
        let pattern = #";\s*([a-zA-Z0-9_$]{1,16})\.[a-zA-Z0-9_$]+\("#
        guard let candidate = firstRegexGroup(pattern: pattern, in: functionBody),
              isValidJSIdentifier(candidate),
              candidate != "a", candidate != "Math", candidate != "String", candidate != "Array" else {
            return nil
        }
        return candidate
    }

    private static func extractFunctionDeclaration(named name: String, in script: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        // Require a clean leading boundary (start/statement delimiter) so short minified names
        // like `ab` never match suffixes (`fooab`) or property assignments (`this.ab`).
        let headerPatterns = [
            #"(?:^|[;\n\r,{]\s*)((?:var\s+|let\s+|const\s+)?"# + escaped + #"\s*=\s*function\s*\([^)]*\)\s*\{)"#,
            #"(?:^|[;\n\r,{]\s*)(function\s+"# + escaped + #"\s*\([^)]*\)\s*\{)"#
        ]
        for pattern in headerPatterns {
            if let range = firstRegexGroupRange(pattern: pattern, in: script),
               let braceStart = script[range].lastIndex(of: "{"),
               let balanced = extractBalancedBlock(in: script, openBraceIndex: braceStart, maxLength: 65_536) {
                let prefix = script[range.lowerBound..<braceStart]
                let full = String(prefix) + balanced
                if full.hasPrefix("function ") || full.hasPrefix("var ") || full.hasPrefix("let ") || full.hasPrefix("const ") {
                    return full
                }
                return "var " + full
            }
        }
        return nil
    }

    private static func extractObjectDeclaration(named name: String, in script: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?:^|[;\n\r,{]\s*)((?:var\s+|let\s+|const\s+)"# + escaped + #"\s*=\s*\{)"#
        guard let range = firstRegexGroupRange(pattern: pattern, in: script),
              let braceStart = script[range].lastIndex(of: "{"),
              let balanced = extractBalancedBlock(in: script, openBraceIndex: braceStart, maxLength: 16_384) else {
            return nil
        }
        let prefix = script[range.lowerBound..<braceStart]
        return String(prefix) + balanced
    }

    /// Scans a balanced `{ ... }` JS block respecting strings, comments (`//`, `/* */`),
    /// regex literals (`/pattern/`), and backslash escapes.
    private static func extractBalancedBlock(
        in source: String,
        openBraceIndex: String.Index,
        maxLength: Int
    ) -> String? {
        var idx = openBraceIndex
        var depth = 0
        var scanned = 0
        var inQuote: Character? = nil
        var inLineComment = false
        var inBlockComment = false
        var inRegex = false
        var inRegexCharClass = false
        var escaped = false
        var lastSignificantChar: Character = "{"

        while idx < source.endIndex && scanned < maxLength {
            let ch = source[idx]
            let nextIdx = source.index(after: idx)
            let nextCh: Character? = nextIdx < source.endIndex ? source[nextIdx] : nil

            if inLineComment {
                if ch == "\n" || ch == "\r" {
                    inLineComment = false
                }
            } else if inBlockComment {
                if ch == "*" && nextCh == "/" {
                    inBlockComment = false
                    idx = source.index(after: nextIdx)
                    scanned += 2
                    continue
                }
            } else if let quote = inQuote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == quote {
                    inQuote = nil
                }
            } else if inRegex {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "[" {
                    inRegexCharClass = true
                } else if ch == "]" {
                    inRegexCharClass = false
                } else if ch == "/" && !inRegexCharClass {
                    inRegex = false
                } else if ch == "\n" || ch == "\r" {
                    inRegex = false
                    inRegexCharClass = false
                }
            } else {
                if ch == "/" && nextCh == "/" {
                    inLineComment = true
                    idx = source.index(after: nextIdx)
                    scanned += 2
                    continue
                } else if ch == "/" && nextCh == "*" {
                    inBlockComment = true
                    idx = source.index(after: nextIdx)
                    scanned += 2
                    continue
                } else if ch == "\"" || ch == "'" || ch == "`" {
                    inQuote = ch
                } else if ch == "/" && canStartRegexLiteral(after: lastSignificantChar) {
                    inRegex = true
                    inRegexCharClass = false
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(source[openBraceIndex..<nextIdx])
                    }
                }
                if !ch.isWhitespace {
                    lastSignificantChar = ch
                }
            }
            idx = nextIdx
            scanned += 1
        }
        return nil
    }

    private static func canStartRegexLiteral(after previous: Character) -> Bool {
        switch previous {
        case "(", ",", "=", ":", "[", "!", "&", "|", "?", "{", "}", ";", "~", "^", "+", "-", "*", "%", "<", ">":
            return true
        default:
            return false
        }
    }

    private static func isValidJSIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 32 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "$"
        }
    }

    private static func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let json = String(data: data, encoding: .utf8),
           json.count >= 2 {
            return String(json.dropFirst().dropLast())
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func firstRegexGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }

    private static func firstRegexGroupRange(pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1 else {
            return nil
        }
        return Range(match.range(at: 1), in: text)
    }

    private static func firstRegexRange(pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return Range(match.range, in: text)
    }
}
