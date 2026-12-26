// ReChordLibrary — Pure-Swift MP4 / M4A (ISO BMFF) metadata & cover-art tagger.
// Mirrors Android Mp4Tagger.kt: edits `moov/udta/meta/ilst` atoms (`©nam`, `©ART`, `aART`,
// `©alb`, `©day`, `trkn`, `disk`, `©gen`, `©lyr`, `covr`) while preserving unmanaged atoms
// and patching every `stco` (32-bit) and `co64` (64-bit) chunk offset by the exact byte delta.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

extension AudioTagEditor {
    // MARK: - MP4 Box Model

    private struct MP4Box {
        let type: String
        let start: Int
        let headerSize: Int
        let size: Int
        let isOpenEnded: Bool

        var bodyStart: Int { start + headerSize }
        var end: Int { start + size }
        var bodySize: Int { size - headerSize }
    }

    private static let managedMP4Atoms: Set<String> = [
        "\u{00A9}nam",
        "\u{00A9}ART",
        "aART",
        "\u{00A9}alb",
        "\u{00A9}day",
        "trkn",
        "disk",
        "\u{00A9}gen",
    ]

    // MARK: - Public Pure In-Memory API

    /// Reads standard iTunes metadata atoms from an MP4/M4A buffer without copying media payloads.
    public static func readMP4Tags(_ rawData: Data) -> AudioTagPayload? {
        rawData.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard let topBoxes = parseMP4Boxes(bytes, range: 0..<bytes.count),
                  let moov = topBoxes.first(where: { $0.type == "moov" }),
                  let moovChildren = parseMP4Boxes(bytes, range: moov.bodyStart..<moov.end) else {
                return nil
            }
            var atoms: [MP4Box]?
            for udta in moovChildren where udta.type == "udta" {
                guard let udtaChildren = parseMP4Boxes(
                    bytes,
                    range: udta.bodyStart..<udta.end,
                    allowTrailingZeroTerminator: true
                ) else { continue }
                for meta in udtaChildren where meta.type == "meta" {
                    guard let metaChildren = parseMP4MetaChildren(bytes: bytes, meta: meta),
                          isITunesMP4Meta(bytes: bytes, metaChildren: metaChildren),
                          let ilst = metaChildren.first(where: { $0.type == "ilst" }),
                          let ilstAtoms = parseMP4Boxes(bytes, range: ilst.bodyStart..<ilst.end) else {
                        continue
                    }
                    atoms = ilstAtoms
                    break
                }
                if atoms != nil { break }
            }
            guard let atoms else { return nil }

            var payload = AudioTagPayload()
            for atom in atoms {
                guard let atomChildren = parseMP4Boxes(bytes, range: atom.bodyStart..<atom.end),
                      let dataBox = atomChildren.first(where: { $0.type == "data" }),
                      dataBox.bodySize >= 8 else {
                    continue
                }
                let typeIndicator = readMP4UInt32BE(bytes, at: dataBox.bodyStart)
                let valStart = dataBox.bodyStart + 8
                let valEnd = dataBox.end
                guard valStart <= valEnd else { continue }
                let valSlice = Array(bytes[valStart..<valEnd])

                switch atom.type {
                case "\u{00A9}nam":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.title = text }
                case "\u{00A9}ART":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.artist = text }
                case "aART":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.albumArtist = text }
                case "\u{00A9}alb":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.album = text }
                case "\u{00A9}day":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.year = text }
                case "\u{00A9}gen":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.genre = text }
                case "\u{00A9}lyr":
                    if let text = decodeMP4Text(valSlice, typeIndicator: typeIndicator) { payload.lyrics = text }
                case "trkn":
                    if valSlice.count >= 4 {
                        let num = Int(UInt16(valSlice[2]) << 8 | UInt16(valSlice[3]))
                        let total = valSlice.count >= 6 ? Int(UInt16(valSlice[4]) << 8 | UInt16(valSlice[5])) : 0
                        if num > 0 {
                            payload.trackNumber = total > 0 ? "\(num)/\(total)" : String(num)
                        }
                    }
                case "disk":
                    if valSlice.count >= 4 {
                        let num = Int(UInt16(valSlice[2]) << 8 | UInt16(valSlice[3]))
                        let total = valSlice.count >= 6 ? Int(UInt16(valSlice[4]) << 8 | UInt16(valSlice[5])) : 0
                        if num > 0 {
                            payload.discNumber = total > 0 ? "\(num)/\(total)" : String(num)
                        }
                    }
                default:
                    break
                }
            }
            return payload
        }
    }

    /// Returns `true` if the MP4/M4A buffer contains a non-empty `moov/udta/meta/ilst/covr` atom.
    public static func mp4ContainsArtwork(_ rawData: Data) -> Bool {
        rawData.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard let topBoxes = parseMP4Boxes(bytes, range: 0..<bytes.count),
                  let moov = topBoxes.first(where: { $0.type == "moov" }),
                  let moovChildren = parseMP4Boxes(bytes, range: moov.bodyStart..<moov.end) else {
                return false
            }
            for udta in moovChildren where udta.type == "udta" {
                guard let udtaChildren = parseMP4Boxes(
                    bytes,
                    range: udta.bodyStart..<udta.end,
                    allowTrailingZeroTerminator: true
                ) else { continue }
                for meta in udtaChildren where meta.type == "meta" {
                    guard let metaChildren = parseMP4MetaChildren(bytes: bytes, meta: meta),
                          isITunesMP4Meta(bytes: bytes, metaChildren: metaChildren),
                          let ilst = metaChildren.first(where: { $0.type == "ilst" }),
                          let atoms = parseMP4Boxes(bytes, range: ilst.bodyStart..<ilst.end),
                          let covr = atoms.first(where: { $0.type == "covr" }),
                          let covrChildren = parseMP4Boxes(bytes, range: covr.bodyStart..<covr.end),
                          let dataBox = covrChildren.first(where: { $0.type == "data" }) else {
                        continue
                    }
                    if dataBox.bodySize > 8 {
                        return true
                    }
                }
            }
            return false
        }
    }

    /// Rewrites MP4/M4A tags and/or embedded cover artwork in a single pass, preserving all
    /// unmanaged `ilst` atoms and updating `stco`/`co64` chunk offsets whenever `moov` changes size
    /// before `mdat`. Fails closed on malformed boxes, absolute fMP4 offsets, or 32-bit overflow.
    public static func rewriteMP4TagsAndArtwork(
        _ rawData: Data,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool = false
    ) throws -> Data {
        try rewriteMP4(
            rawData,
            tags: tags,
            lyricsOverride: nil,
            artworkData: artworkData,
            artworkIsPng: artworkIsPng
        )
    }

    /// Rewrites only the MP4/M4A `©lyr` atom in a single pass while preserving every existing
    /// managed and unmanaged `ilst` atom, cover artwork, and `udta` sibling.
    static func rewriteMP4Lyrics(_ rawData: Data, lyrics: String) throws -> Data {
        try rewriteMP4(
            rawData,
            tags: nil,
            lyricsOverride: lyrics,
            artworkData: nil,
            artworkIsPng: false
        )
    }

    private static func rewriteMP4(
        _ rawData: Data,
        tags: AudioTagPayload?,
        lyricsOverride: String?,
        artworkData: Data?,
        artworkIsPng: Bool
    ) throws -> Data {
        try rawData.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes.count >= 16,
                  let topBoxes = parseMP4Boxes(bytes, range: 0..<bytes.count),
                  let ftyp = topBoxes.first(where: { $0.type == "ftyp" }),
                  ftyp.size >= 12,
                  let moov = topBoxes.first(where: { $0.type == "moov" }) else {
                throw AudioTagEditorError.malformedContainer("Missing valid MP4 ftyp/moov boxes.")
            }

            guard let moovChildren = parseMP4Boxes(bytes, range: moov.bodyStart..<moov.end) else {
                throw AudioTagEditorError.malformedContainer("Malformed children inside MP4 moov box.")
            }

            let existingUdtas = moovChildren.filter { $0.type == "udta" }
            let newUdta = try buildUpdatedMP4Udta(
                bytes: bytes,
                existingUdtas: existingUdtas,
                tags: tags,
                lyricsOverride: lyricsOverride,
                artworkData: artworkData,
                artworkIsPng: artworkIsPng
            )

            // Assemble updated `moov` body (preserve all non-udta children in original order,
            // deduplicating any duplicate `udta` boxes and materializing explicit sizes on open-ended boxes).
            var newMoovBody = Data()
            var insertedUdta = false
            for child in moovChildren {
                if child.type == "udta" {
                    if !insertedUdta {
                        newMoovBody.append(newUdta)
                        insertedUdta = true
                    }
                } else {
                    try appendPreservedMP4Box(child, from: bytes, to: &newMoovBody)
                }
            }
            if !insertedUdta {
                newMoovBody.append(newUdta)
            }

            let newMoovTotalSize = 8 + newMoovBody.count
            guard newMoovTotalSize <= Int(UInt32.max) else {
                throw AudioTagEditorError.malformedContainer("Updated MP4 moov box exceeds 4 GiB limit.")
            }

            var newMoov = Data()
            newMoov.append(contentsOf: encodeUInt32BE(newMoovTotalSize))
            newMoov.append(contentsOf: "moov".utf8)
            newMoov.append(newMoovBody)

            let delta = Int64(newMoov.count) - Int64(moov.size)
            if delta != 0 {
                if containsUnpatchableFragmentedOffsets(
                    topBoxes: topBoxes,
                    moovStart: moov.start,
                    moovEnd: moov.end,
                    in: bytes
                ) {
                    throw AudioTagEditorError.malformedContainer(
                        "Fragmented MP4 contains absolute moof/mfra or pre-moov sidx offsets that cannot be safely shifted."
                    )
                }
                var moovBytes = [UInt8](newMoov)
                try patchMP4ChunkOffsets(in: &moovBytes, range: 8..<moovBytes.count, afterOffset: UInt64(moov.end), delta: delta)
                newMoov = Data(moovBytes)
            }

            var output = Data()
            output.reserveCapacity(max(0, bytes.count + Int(delta)))
            if moov.start > 0 {
                appendBufferSlice(bytes, range: 0..<moov.start, to: &output)
            }
            output.append(newMoov)
            if moov.end < bytes.count {
                appendBufferSlice(bytes, range: moov.end..<bytes.count, to: &output)
            }
            return output
        }
    }

    // MARK: - Private Box Parsing & Construction

    private static func parseMP4Boxes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        allowTrailingZeroTerminator: Bool = false
    ) -> [MP4Box]? {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else { return nil }
        var boxes: [MP4Box] = []
        var pos = range.lowerBound
        let limit = range.upperBound

        while pos < limit {
            if allowTrailingZeroTerminator,
               limit - pos == 4,
               bytes[pos] == 0, bytes[pos + 1] == 0, bytes[pos + 2] == 0, bytes[pos + 3] == 0 {
                break
            }
            guard pos + 8 <= limit else { return nil }
            let rawSize32 = UInt32(bytes[pos]) << 24
                | UInt32(bytes[pos + 1]) << 16
                | UInt32(bytes[pos + 2]) << 8
                | UInt32(bytes[pos + 3])
            guard let type = String(bytes: bytes[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) else {
                return nil
            }

            let headerSize: Int
            let boxSize: Int
            let isOpenEnded: Bool
            if rawSize32 == 1 {
                guard pos + 16 <= limit else { return nil }
                let size64 = readMP4UInt64BE(bytes, at: pos + 8)
                guard size64 >= 16, size64 <= UInt64(limit - pos) else { return nil }
                headerSize = 16
                boxSize = Int(size64)
                isOpenEnded = false
            } else if rawSize32 == 0 {
                headerSize = 8
                boxSize = limit - pos
                isOpenEnded = true
            } else {
                guard rawSize32 >= 8, Int(rawSize32) <= limit - pos else { return nil }
                headerSize = 8
                boxSize = Int(rawSize32)
                isOpenEnded = false
            }

            boxes.append(MP4Box(type: type, start: pos, headerSize: headerSize, size: boxSize, isOpenEnded: isOpenEnded))
            pos += boxSize
        }
        return boxes
    }

    /// Detects fragmented MP4 files whose absolute byte offsets (`mfra`, `tfhd` `base-data-offset-present`,
    /// or a `sidx` segment index box preceding `moov` whose `first_offset` targets fragments after `moov`)
    /// would be invalidated by shifting boxes after `moov`. Standard YouTube DASH fMP4 (`ftyp -> moov -> sidx -> moof`)
    /// uses relative offsets after `moov` and passes cleanly.
    private static func containsUnpatchableFragmentedOffsets(
        topBoxes: [MP4Box],
        moovStart: Int,
        moovEnd: Int,
        in bytes: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let hasPostMoovMedia = topBoxes.contains { ($0.type == "moof" || $0.type == "mdat") && $0.start >= moovEnd }
        for box in topBoxes {
            if box.type == "mfra" {
                return true
            }
            if box.type == "sidx", box.end <= moovStart, hasPostMoovMedia {
                return true
            }
            if box.type == "moof", box.start >= moovEnd {
                guard let moofChildren = parseMP4Boxes(bytes, range: box.bodyStart..<box.end) else {
                    return true
                }
                for child in moofChildren where child.type == "traf" {
                    guard let trafChildren = parseMP4Boxes(bytes, range: child.bodyStart..<child.end) else {
                        return true
                    }
                    for trafChild in trafChildren where trafChild.type == "tfhd" {
                        guard trafChild.bodySize >= 4 else { return true }
                        let flags = (UInt32(bytes[trafChild.bodyStart + 1]) << 16)
                            | (UInt32(bytes[trafChild.bodyStart + 2]) << 8)
                            | UInt32(bytes[trafChild.bodyStart + 3])
                        if (flags & 0x000001) != 0 {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    private static func appendBufferSlice(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        to out: inout Data
    ) {
        guard !range.isEmpty, let base = bytes.baseAddress else { return }
        out.append(base.advanced(by: range.lowerBound), count: range.count)
    }

    private static func appendPreservedMP4Box(
        _ box: MP4Box,
        from bytes: UnsafeBufferPointer<UInt8>,
        to out: inout Data
    ) throws {
        if box.isOpenEnded {
            guard box.size >= 8, box.size <= Int(UInt32.max) else {
                throw AudioTagEditorError.malformedContainer("Open-ended MP4 box '\(box.type)' exceeds 4 GiB limit.")
            }
            out.append(contentsOf: encodeUInt32BE(box.size))
            appendBufferSlice(bytes, range: (box.start + 4)..<box.end, to: &out)
        } else {
            appendBufferSlice(bytes, range: box.start..<box.end, to: &out)
        }
    }

    /// Parses children of an MP4 `meta` box, accepting both ISO BMFF FullBox (`4`-byte version/flags header)
    /// and legacy QuickTime `meta` boxes that omit the 4-byte header and begin directly with child atoms.
    private static func parseMP4MetaChildren(
        bytes: UnsafeBufferPointer<UInt8>,
        meta: MP4Box
    ) -> [MP4Box]? {
        if meta.bodySize >= 4,
           let isoChildren = parseMP4Boxes(bytes, range: (meta.bodyStart + 4)..<meta.end) {
            return isoChildren
        }
        if let qtChildren = parseMP4Boxes(bytes, range: meta.bodyStart..<meta.end),
           qtChildren.contains(where: { $0.type == "hdlr" || $0.type == "ilst" || $0.type == "keys" }) {
            return qtChildren
        }
        return nil
    }

    /// Returns `true` if a `meta` box's children belong to an iTunes `mdir` metadata container
    /// (absent `keys` box, and either absent `hdlr` or `hdlr` `handler_type == "mdir"`).
    /// Non-iTunes `meta` containers such as QuickTime `mdta`/`keys` are preserved untouched.
    private static func isITunesMP4Meta(
        bytes: UnsafeBufferPointer<UInt8>,
        metaChildren: [MP4Box]
    ) -> Bool {
        if metaChildren.contains(where: { $0.type == "keys" }) {
            return false
        }
        guard let hdlr = metaChildren.first(where: { $0.type == "hdlr" }) else {
            return true
        }
        guard hdlr.bodySize >= 12,
              let handlerType = String(
                  bytes: bytes[(hdlr.bodyStart + 8)..<(hdlr.bodyStart + 12)],
                  encoding: .isoLatin1
              ) else {
            return false
        }
        return handlerType == "mdir" || handlerType == "\0\0\0\0"
    }

    private static func buildUpdatedMP4Udta(
        bytes: UnsafeBufferPointer<UInt8>,
        existingUdtas: [MP4Box],
        tags: AudioTagPayload?,
        lyricsOverride: String?,
        artworkData: Data?,
        artworkIsPng: Bool
    ) throws -> Data {
        var preservedUdtaSiblings = Data()
        var preservedHdlrBox: Data?
        var preservedMetaSiblings = Data()
        var preservedIlstAtoms = Data()
        let replacingLyrics = (lyricsOverride != nil) || (tags != nil && !(tags?.lyrics.isEmpty ?? true))

        for udta in existingUdtas {
            guard let udtaChildren = parseMP4Boxes(
                bytes,
                range: udta.bodyStart..<udta.end,
                allowTrailingZeroTerminator: true
            ) else {
                throw AudioTagEditorError.malformedContainer("Malformed children inside existing MP4 udta box.")
            }
            for child in udtaChildren {
                if child.type == "meta" {
                    guard let metaChildren = parseMP4MetaChildren(bytes: bytes, meta: child) else {
                        throw AudioTagEditorError.malformedContainer("Malformed children inside existing MP4 meta box.")
                    }
                    guard isITunesMP4Meta(bytes: bytes, metaChildren: metaChildren) else {
                        try appendPreservedMP4Box(child, from: bytes, to: &preservedUdtaSiblings)
                        continue
                    }
                    for mChild in metaChildren {
                        if mChild.type == "ilst" {
                            guard let atoms = parseMP4Boxes(bytes, range: mChild.bodyStart..<mChild.end) else {
                                throw AudioTagEditorError.malformedContainer("Malformed atoms inside existing MP4 ilst box.")
                            }
                            for atom in atoms {
                                let dropForTags = (tags != nil && managedMP4Atoms.contains(atom.type))
                                let dropForLyrics = (replacingLyrics && atom.type == "\u{00A9}lyr")
                                let dropForCover = (artworkData != nil && atom.type == "covr")
                                if !dropForTags && !dropForLyrics && !dropForCover {
                                    try appendPreservedMP4Box(atom, from: bytes, to: &preservedIlstAtoms)
                                }
                            }
                        } else if mChild.type == "hdlr" {
                            if preservedHdlrBox == nil {
                                var hdlrData = Data()
                                try appendPreservedMP4Box(mChild, from: bytes, to: &hdlrData)
                                preservedHdlrBox = hdlrData
                            }
                        } else {
                            try appendPreservedMP4Box(mChild, from: bytes, to: &preservedMetaSiblings)
                        }
                    }
                } else {
                    try appendPreservedMP4Box(child, from: bytes, to: &preservedUdtaSiblings)
                }
            }
        }

        var ilstBody = preservedIlstAtoms
        if let tags {
            if !tags.title.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}nam", value: tags.title)) }
            if !tags.artist.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}ART", value: tags.artist)) }
            if !tags.albumArtist.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "aART", value: tags.albumArtist)) }
            if !tags.album.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}alb", value: tags.album)) }
            if !tags.year.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}day", value: tags.year)) }
            if !tags.genre.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}gen", value: tags.genre)) }
            if !tags.lyrics.isEmpty { ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}lyr", value: tags.lyrics)) }
            if let (track, total) = parseIndexPair(tags.trackNumber), track > 0 {
                ilstBody.append(makeMP4BinaryPairAtom(fourCC: "trkn", number: track, total: total, totalBytes: 8))
            }
            if let (disc, total) = parseIndexPair(tags.discNumber), disc > 0 {
                ilstBody.append(makeMP4BinaryPairAtom(fourCC: "disk", number: disc, total: total, totalBytes: 6))
            }
        } else if let lyricsOverride, !lyricsOverride.isEmpty {
            ilstBody.append(makeMP4TextAtom(fourCC: "\u{00A9}lyr", value: lyricsOverride))
        }
        if let artworkData, !artworkData.isEmpty {
            let typeCode: Int = artworkIsPng ? 14 : 13 // 13 = JPEG, 14 = PNG
            ilstBody.append(makeMP4DataAtom(fourCC: "covr", typeIndicator: typeCode, payload: artworkData))
        }

        let ilstBox = wrapMP4Box(fourCC: "ilst", body: ilstBody)
        var metaBody = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version + flags
        // ISO 14496-12 §8.11.1: `hdlr` must be the first child box inside `meta`.
        metaBody.append(preservedHdlrBox ?? makeMP4MetaHdlrBox())
        metaBody.append(preservedMetaSiblings)
        metaBody.append(ilstBox)

        let metaBox = wrapMP4Box(fourCC: "meta", body: metaBody)
        var udtaBody = preservedUdtaSiblings
        udtaBody.append(metaBox)
        return wrapMP4Box(fourCC: "udta", body: udtaBody)
    }

    private static func makeMP4MetaHdlrBox() -> Data {
        // ISO BMFF `hdlr` box for iTunes `mdir` / `appl` metadata.
        var body = Data([0x00, 0x00, 0x00, 0x00]) // version + flags
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // pre_defined
        body.append(contentsOf: "mdir".utf8) // handler_type
        body.append(contentsOf: "appl".utf8) // manufacturer
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // reserved
        body.append(0x00) // empty null-terminated name
        return wrapMP4Box(fourCC: "hdlr", body: body)
    }

    private static func makeMP4TextAtom(fourCC: String, value: String) -> Data {
        makeMP4DataAtom(fourCC: fourCC, typeIndicator: 1, payload: Data(value.utf8))
    }

    private static func makeMP4BinaryPairAtom(fourCC: String, number: Int, total: Int, totalBytes: Int) -> Data {
        let clampedNum = UInt16(min(max(0, number), Int(UInt16.max)))
        let clampedTot = UInt16(min(max(0, total), Int(UInt16.max)))
        var payload = Data(repeating: 0, count: totalBytes)
        payload[2] = UInt8((clampedNum >> 8) & 0xFF)
        payload[3] = UInt8(clampedNum & 0xFF)
        if totalBytes >= 6 {
            payload[4] = UInt8((clampedTot >> 8) & 0xFF)
            payload[5] = UInt8(clampedTot & 0xFF)
        }
        return makeMP4DataAtom(fourCC: fourCC, typeIndicator: 0, payload: payload)
    }

    private static func makeMP4DataAtom(fourCC: String, typeIndicator: Int, payload: Data) -> Data {
        var dataBody = Data()
        dataBody.append(contentsOf: encodeUInt32BE(typeIndicator))
        dataBody.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // locale
        dataBody.append(payload)
        let dataBox = wrapMP4Box(fourCC: "data", body: dataBody)
        return wrapMP4Box(fourCC: fourCC, body: dataBox)
    }

    private static func wrapMP4Box(fourCC: String, body: Data) -> Data {
        let fourCCBytes = Array(fourCC.data(using: .isoLatin1) ?? Data("????".utf8))
        var out = Data()
        out.append(contentsOf: encodeUInt32BE(8 + body.count))
        out.append(contentsOf: fourCCBytes.prefix(4))
        out.append(body)
        return out
    }

    private static func patchMP4ChunkOffsets(
        in bytes: inout [UInt8],
        range: Range<Int>,
        afterOffset: UInt64,
        delta: Int64
    ) throws {
        guard let children = bytes.withUnsafeBufferPointer({ parseMP4Boxes($0, range: range) }) else {
            throw AudioTagEditorError.malformedContainer("Malformed container box while patching MP4 chunk offsets.")
        }
        let containers: Set<String> = ["trak", "mdia", "minf", "stbl", "edts"]
        for box in children {
            if containers.contains(box.type) {
                try patchMP4ChunkOffsets(in: &bytes, range: box.bodyStart..<box.end, afterOffset: afterOffset, delta: delta)
            } else if box.type == "stco" {
                guard box.bodySize >= 8 else {
                    throw AudioTagEditorError.malformedContainer("Truncated MP4 stco box.")
                }
                let entryCount = readUInt32BE(bytes, at: box.bodyStart + 4)
                guard entryCount >= 0, 8 + entryCount * 4 <= box.bodySize else {
                    throw AudioTagEditorError.malformedContainer("Invalid MP4 stco entry count.")
                }
                var cursor = box.bodyStart + 8
                for _ in 0..<entryCount {
                    let oldVal = UInt64(
                        UInt32(bytes[cursor]) << 24
                        | UInt32(bytes[cursor + 1]) << 16
                        | UInt32(bytes[cursor + 2]) << 8
                        | UInt32(bytes[cursor + 3])
                    )
                    if oldVal >= afterOffset {
                        let shifted = Int64(oldVal) + delta
                        guard shifted >= 0, shifted <= Int64(UInt32.max) else {
                            throw AudioTagEditorError.malformedContainer("MP4 stco offset overflow after metadata resize.")
                        }
                        let newVal = UInt32(shifted)
                        bytes[cursor] = UInt8((newVal >> 24) & 0xFF)
                        bytes[cursor + 1] = UInt8((newVal >> 16) & 0xFF)
                        bytes[cursor + 2] = UInt8((newVal >> 8) & 0xFF)
                        bytes[cursor + 3] = UInt8(newVal & 0xFF)
                    }
                    cursor += 4
                }
            } else if box.type == "co64" {
                guard box.bodySize >= 8 else {
                    throw AudioTagEditorError.malformedContainer("Truncated MP4 co64 box.")
                }
                let entryCount = readUInt32BE(bytes, at: box.bodyStart + 4)
                guard entryCount >= 0, 8 + entryCount * 8 <= box.bodySize else {
                    throw AudioTagEditorError.malformedContainer("Invalid MP4 co64 entry count.")
                }
                var cursor = box.bodyStart + 8
                for _ in 0..<entryCount {
                    let oldVal = readUInt64BE(bytes, at: cursor)
                    if oldVal >= afterOffset {
                        let shifted: UInt64
                        if delta >= 0 {
                            let (val, overflow) = oldVal.addingReportingOverflow(UInt64(delta))
                            guard !overflow else {
                                throw AudioTagEditorError.malformedContainer("MP4 co64 offset overflow.")
                            }
                            shifted = val
                        } else {
                            let sub = UInt64(-delta)
                            guard oldVal >= sub else {
                                throw AudioTagEditorError.malformedContainer("MP4 co64 offset underflow.")
                            }
                            shifted = oldVal - sub
                        }
                        writeUInt64BE(&bytes, at: cursor, value: shifted)
                    }
                    cursor += 8
                }
            }
        }
    }

    private static func decodeMP4Text(_ bytes: [UInt8], typeIndicator: Int) -> String? {
        let str: String?
        switch typeIndicator {
        case 1: str = String(bytes: bytes, encoding: .utf8)
        case 2: str = String(bytes: bytes, encoding: .utf16BigEndian)
        default: str = String(bytes: bytes, encoding: .utf8)
        }
        return str?.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func parseIndexPair(_ raw: String) -> (Int, Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/")
        guard let first = parts.first, let num = Int(first.trimmingCharacters(in: .whitespaces)), num > 0 else {
            return nil
        }
        let tot = parts.count > 1 ? (Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0) : 0
        return (num, max(0, tot))
    }

    private static func readMP4UInt32BE(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> Int {
        (Int(bytes[offset]) << 24)
            | (Int(bytes[offset + 1]) << 16)
            | (Int(bytes[offset + 2]) << 8)
            | Int(bytes[offset + 3])
    }

    private static func readMP4UInt64BE(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result = (result << 8) | UInt64(bytes[offset + i])
        }
        return result
    }

    private static func readUInt64BE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result = (result << 8) | UInt64(bytes[offset + i])
        }
        return result
    }

    private static func writeUInt64BE(_ bytes: inout [UInt8], at offset: Int, value: UInt64) {
        for i in 0..<8 {
            bytes[offset + i] = UInt8((value >> UInt64((7 - i) * 8)) & 0xFF)
        }
    }
}
