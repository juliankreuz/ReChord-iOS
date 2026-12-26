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

    /// Reads standard iTunes metadata atoms from an MP4/M4A buffer.
    public static func readMP4Tags(_ rawData: Data) -> AudioTagPayload? {
        let bytes = [UInt8](rawData)
        guard let topBoxes = parseMP4Boxes(bytes, range: 0..<bytes.count),
              let moov = topBoxes.first(where: { $0.type == "moov" }),
              let moovChildren = parseMP4Boxes(bytes, range: moov.bodyStart..<moov.end),
              let udta = moovChildren.first(where: { $0.type == "udta" }),
              let udtaChildren = parseMP4Boxes(bytes, range: udta.bodyStart..<udta.end),
              let meta = udtaChildren.first(where: { $0.type == "meta" }),
              meta.bodySize >= 4,
              let metaChildren = parseMP4Boxes(bytes, range: (meta.bodyStart + 4)..<meta.end),
              let ilst = metaChildren.first(where: { $0.type == "ilst" }),
              let atoms = parseMP4Boxes(bytes, range: ilst.bodyStart..<ilst.end) else {
            return nil
        }

        var payload = AudioTagPayload()
        for atom in atoms {
            guard let atomChildren = parseMP4Boxes(bytes, range: atom.bodyStart..<atom.end),
                  let dataBox = atomChildren.first(where: { $0.type == "data" }),
                  dataBox.bodySize >= 8 else {
                continue
            }
            let typeIndicator = readUInt32BE(bytes, at: dataBox.bodyStart)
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
                    if num > 0 { payload.trackNumber = String(num) }
                }
            case "disk":
                if valSlice.count >= 4 {
                    let num = Int(UInt16(valSlice[2]) << 8 | UInt16(valSlice[3]))
                    if num > 0 { payload.discNumber = String(num) }
                }
            default:
                break
            }
        }
        return payload
    }

    /// Returns `true` if the MP4/M4A buffer contains a non-empty `moov/udta/meta/ilst/covr` atom.
    public static func mp4ContainsArtwork(_ rawData: Data) -> Bool {
        let bytes = [UInt8](rawData)
        guard let topBoxes = parseMP4Boxes(bytes, range: 0..<bytes.count),
              let moov = topBoxes.first(where: { $0.type == "moov" }),
              let moovChildren = parseMP4Boxes(bytes, range: moov.bodyStart..<moov.end),
              let udta = moovChildren.first(where: { $0.type == "udta" }),
              let udtaChildren = parseMP4Boxes(bytes, range: udta.bodyStart..<udta.end),
              let meta = udtaChildren.first(where: { $0.type == "meta" }),
              meta.bodySize >= 4,
              let metaChildren = parseMP4Boxes(bytes, range: (meta.bodyStart + 4)..<meta.end),
              let ilst = metaChildren.first(where: { $0.type == "ilst" }),
              let atoms = parseMP4Boxes(bytes, range: ilst.bodyStart..<ilst.end),
              let covr = atoms.first(where: { $0.type == "covr" }),
              let covrChildren = parseMP4Boxes(bytes, range: covr.bodyStart..<covr.end),
              let dataBox = covrChildren.first(where: { $0.type == "data" }) else {
            return false
        }
        return dataBox.bodySize > 8
    }

    /// Rewrites MP4/M4A tags and/or embedded cover artwork in a single pass, preserving all
    /// unmanaged `ilst` atoms and updating `stco`/`co64` chunk offsets whenever `moov` changes size
    /// before `mdat`. Fails closed on malformed boxes or 32-bit offset overflow.
    public static func rewriteMP4TagsAndArtwork(
        _ rawData: Data,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool = false
    ) throws -> Data {
        let bytes = [UInt8](rawData)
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

        let existingUdta = moovChildren.first(where: { $0.type == "udta" })
        let newUdta = try buildUpdatedMP4Udta(
            bytes: bytes,
            existingUdta: existingUdta,
            tags: tags,
            artworkData: artworkData,
            artworkIsPng: artworkIsPng
        )

        // Assemble updated `moov` body (preserve all non-udta children in original order,
        // materializing explicit sizes on any open-ended `size == 0` sibling boxes).
        var newMoovBody = Data()
        var insertedUdta = false
        for child in moovChildren {
            if child.type == "udta" {
                newMoovBody.append(newUdta)
                insertedUdta = true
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
            var moovBytes = [UInt8](newMoov)
            try patchMP4ChunkOffsets(in: &moovBytes, range: 8..<moovBytes.count, afterOffset: UInt64(moov.end), delta: delta)
            newMoov = Data(moovBytes)
        }

        var output = Data()
        output.reserveCapacity(max(0, bytes.count + Int(delta)))
        if moov.start > 0 {
            output.append(contentsOf: bytes[0..<moov.start])
        }
        output.append(newMoov)
        if moov.end < bytes.count {
            output.append(contentsOf: bytes[moov.end..<bytes.count])
        }
        return output
    }

    // MARK: - Private Box Parsing & Construction

    private static func parseMP4Boxes(_ bytes: [UInt8], range: Range<Int>) -> [MP4Box]? {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else { return nil }
        var boxes: [MP4Box] = []
        var pos = range.lowerBound
        let limit = range.upperBound

        while pos < limit {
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
                let size64 = readUInt64BE(bytes, at: pos + 8)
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

    private static func appendPreservedMP4Box(_ box: MP4Box, from bytes: [UInt8], to out: inout Data) throws {
        if box.isOpenEnded {
            guard box.size >= 8, box.size <= Int(UInt32.max) else {
                throw AudioTagEditorError.malformedContainer("Open-ended MP4 box '\(box.type)' exceeds 4 GiB limit.")
            }
            out.append(contentsOf: encodeUInt32BE(box.size))
            out.append(contentsOf: bytes[(box.start + 4)..<box.end])
        } else {
            out.append(contentsOf: bytes[box.start..<box.end])
        }
    }

    private static func buildUpdatedMP4Udta(
        bytes: [UInt8],
        existingUdta: MP4Box?,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool
    ) throws -> Data {
        var preservedUdtaSiblings = Data()
        var preservedMetaSiblings = Data()
        var preservedIlstAtoms = Data()
        var hasHdlr = false

        if let udta = existingUdta {
            guard let udtaChildren = parseMP4Boxes(bytes, range: udta.bodyStart..<udta.end) else {
                throw AudioTagEditorError.malformedContainer("Malformed children inside existing MP4 udta box.")
            }
            for child in udtaChildren {
                if child.type == "meta" {
                    guard child.bodySize >= 4,
                          let metaChildren = parseMP4Boxes(bytes, range: (child.bodyStart + 4)..<child.end) else {
                        throw AudioTagEditorError.malformedContainer("Malformed children inside existing MP4 meta box.")
                    }
                    for mChild in metaChildren {
                        if mChild.type == "ilst" {
                            guard let atoms = parseMP4Boxes(bytes, range: mChild.bodyStart..<mChild.end) else {
                                throw AudioTagEditorError.malformedContainer("Malformed atoms inside existing MP4 ilst box.")
                            }
                            for atom in atoms {
                                let dropForTags = (tags != nil && managedMP4Atoms.contains(atom.type))
                                let dropForLyrics = (tags != nil && !(tags?.lyrics.isEmpty ?? true) && atom.type == "\u{00A9}lyr")
                                let dropForCover = (artworkData != nil && atom.type == "covr")
                                if !dropForTags && !dropForLyrics && !dropForCover {
                                    try appendPreservedMP4Box(atom, from: bytes, to: &preservedIlstAtoms)
                                }
                            }
                        } else {
                            if mChild.type == "hdlr" { hasHdlr = true }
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
        }
        if let artworkData, !artworkData.isEmpty {
            let typeCode: Int = artworkIsPng ? 14 : 13 // 13 = JPEG, 14 = PNG
            ilstBody.append(makeMP4DataAtom(fourCC: "covr", typeIndicator: typeCode, payload: artworkData))
        }

        let ilstBox = wrapMP4Box(fourCC: "ilst", body: ilstBody)
        var metaBody = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version + flags
        if !hasHdlr {
            metaBody.append(makeMP4MetaHdlrBox())
        }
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
        guard let children = parseMP4Boxes(bytes, range: range) else {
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
