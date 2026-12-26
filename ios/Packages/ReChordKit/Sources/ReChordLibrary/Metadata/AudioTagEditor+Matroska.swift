// ReChordLibrary — Pure-Swift EBML / Matroska (.webm) metadata & cover-art tagger.
// Mirrors Android MatroskaTagCodec.kt: writes top-level Matroska `Tags` (`0x1254C367`)
// (`TITLE`, `ARTIST`, `ALBUM_ARTIST`, `ALBUM`, `DATE_RELEASED`, `PART_NUMBER`, `GENRE`, `LYRICS`)
// and `Attachments` (`0x1941A469`) (`cover.jpg` / `cover.png`), updating finite Segment sizes
// safely while preserving unknown-size streaming segments and all audio Cluster elements.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

extension AudioTagEditor {
    // MARK: - EBML / Matroska Element IDs

    private enum MatroskaID {
        static let ebmlHeader: UInt32 = 0x1A45DFA3
        static let segment: UInt32 = 0x18538067
        static let voidElement: UInt32 = 0xEC
        static let seekHead: UInt32 = 0x114D9B74
        static let info: UInt32 = 0x1549A966
        static let tracks: UInt32 = 0x1654AE6B
        static let chapters: UInt32 = 0x1043A770
        static let cluster: UInt32 = 0x1F43B675
        static let cues: UInt32 = 0x1C53BB6B
        static let tags: UInt32 = 0x1254C367
        static let tag: UInt32 = 0x7373
        static let targets: UInt32 = 0x63C0
        static let targetTypeValue: UInt32 = 0x68CA
        static let simpleTag: UInt32 = 0x67C8
        static let tagName: UInt32 = 0x45A3
        static let tagString: UInt32 = 0x4487
        static let attachments: UInt32 = 0x1941A469
        static let attachedFile: UInt32 = 0x61A7
        static let fileDescription: UInt32 = 0x467E
        static let fileName: UInt32 = 0x466E
        static let fileMimeType: UInt32 = 0x4660
        static let fileData: UInt32 = 0x465C
        static let fileUID: UInt32 = 0x46AE

        static let knownLevel1IDs: Set<UInt32> = [
            seekHead, info, tracks, chapters, cluster, cues, tags, attachments,
        ]
    }

    private static let managedMatroskaTagNames: Set<String> = [
        "TITLE", "ARTIST", "ALBUM_ARTIST", "ALBUMARTIST",
        "ALBUM", "DATE_RELEASED", "DATE", "YEAR",
        "PART_NUMBER", "TRACKNUMBER", "DISCNUMBER", "DISC_NUMBER",
        "GENRE",
    ]

    private struct EBMLElement {
        let id: UInt32
        let start: Int
        let dataStart: Int
        let dataEnd: Int
        let sizeFieldLength: Int
        let isUnknownSize: Bool
    }

    // MARK: - Public API

    /// Reads Matroska `Tags` (`TITLE`, `ARTIST`, `ALBUM_ARTIST`, `ALBUM`, `DATE_RELEASED`,
    /// `PART_NUMBER`, `GENRE`, `LYRICS`) from a `.webm` file URL off the main thread.
    public static func readMatroskaTags(from url: URL) -> AudioTagPayload? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return readMatroskaTags(data)
    }

    /// Reads Matroska `Tags` from an in-memory `.webm` buffer.
    public static func readMatroskaTags(_ rawData: Data) -> AudioTagPayload? {
        let bytes = [UInt8](rawData)
        guard let segment = locateMatroskaSegment(in: bytes) else { return nil }
        var payload = AudioTagPayload()
        var foundAnyTag = false

        var pos = segment.dataStart
        while pos < segment.dataEnd {
            guard let child = readEBMLElement(bytes, at: pos, limit: segment.dataEnd) else { break }
            let effectiveEnd = resolvedLevel1End(for: child, in: bytes, segmentEnd: segment.dataEnd)
            if child.id == MatroskaID.tags {
                parseMatroskaTagsElement(bytes, range: child.dataStart..<effectiveEnd, into: &payload, foundAny: &foundAnyTag)
            }
            if effectiveEnd <= pos { break }
            pos = effectiveEnd
        }
        return foundAnyTag ? payload : nil
    }

    /// Extracts embedded front-cover artwork bytes from a `.webm` Matroska `Attachments` element.
    public static func extractMatroskaArtwork(from url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return extractMatroskaArtwork(data)
    }

    /// Extracts embedded cover artwork bytes from an in-memory `.webm` buffer.
    public static func extractMatroskaArtwork(_ rawData: Data) -> Data? {
        let bytes = [UInt8](rawData)
        guard let segment = locateMatroskaSegment(in: bytes) else { return nil }

        var pos = segment.dataStart
        while pos < segment.dataEnd {
            guard let child = readEBMLElement(bytes, at: pos, limit: segment.dataEnd) else { break }
            let effectiveEnd = resolvedLevel1End(for: child, in: bytes, segmentEnd: segment.dataEnd)
            if child.id == MatroskaID.attachments {
                if let art = parseMatroskaAttachmentsElement(bytes, range: child.dataStart..<effectiveEnd) {
                    return art
                }
            }
            if effectiveEnd <= pos { break }
            pos = effectiveEnd
        }
        return nil
    }

    /// Rewrites Matroska `.webm` `Tags` and/or `Attachments` in a single pass.
    /// Replaced `Tags` / `Attachments` elements are overwritten in place with an equal-length Matroska
    /// `Void` (`0xEC`) element so all `SeekHead` / `Cues` / `Cluster` relative byte offsets remain intact,
    /// while unmanaged `SimpleTag` entries and non-cover `AttachedFile` entries are preserved.
    public static func rewriteMatroskaTagsAndArtwork(
        _ rawData: Data,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool = false
    ) throws -> Data {
        let bytes = [UInt8](rawData)
        guard let segment = locateMatroskaSegment(in: bytes) else {
            throw AudioTagEditorError.malformedContainer("Missing valid EBML/Matroska Segment header.")
        }

        var preservedBody = Data()
        preservedBody.reserveCapacity(segment.dataEnd - segment.dataStart)
        var preservedUnmanagedSimpleTags: [Data] = []
        var preservedNonCoverAttachments: [Data] = []
        var pos = segment.dataStart

        while pos < segment.dataEnd {
            guard let child = readEBMLElement(bytes, at: pos, limit: segment.dataEnd) else {
                throw AudioTagEditorError.malformedContainer("Truncated or malformed Level-1 EBML element inside Matroska Segment.")
            }
            let effectiveEnd = resolvedLevel1End(for: child, in: bytes, segmentEnd: segment.dataEnd)
            guard effectiveEnd > pos, effectiveEnd <= segment.dataEnd else {
                throw AudioTagEditorError.malformedContainer("Invalid Level-1 EBML element bounds inside Matroska Segment.")
            }

            let replaceTags = (tags != nil && child.id == MatroskaID.tags)
            let replaceAttachments = (artworkData != nil && child.id == MatroskaID.attachments)

            if replaceTags {
                preservedUnmanagedSimpleTags.append(
                    contentsOf: extractUnmanagedMatroskaSimpleTags(
                        bytes,
                        range: child.dataStart..<effectiveEnd,
                        droppingLyrics: !(tags?.lyrics.isEmpty ?? true)
                    )
                )
                guard let voidPad = makeMatroskaVoidElement(totalLength: effectiveEnd - child.start) else {
                    throw AudioTagEditorError.malformedContainer("Cannot replace Matroska Tags element in place without shifting offsets.")
                }
                preservedBody.append(voidPad)
            } else if replaceAttachments {
                preservedNonCoverAttachments.append(
                    contentsOf: extractNonCoverMatroskaAttachments(bytes, range: child.dataStart..<effectiveEnd)
                )
                guard let voidPad = makeMatroskaVoidElement(totalLength: effectiveEnd - child.start) else {
                    throw AudioTagEditorError.malformedContainer("Cannot replace Matroska Attachments element in place without shifting offsets.")
                }
                preservedBody.append(voidPad)
            } else {
                preservedBody.append(contentsOf: bytes[child.start..<effectiveEnd])
            }
            pos = effectiveEnd
        }

        var appended = Data()
        if let tags,
           let tagsElement = buildMatroskaTagsElement(tags, preserving: preservedUnmanagedSimpleTags) {
            appended.append(tagsElement)
        }
        if let artworkData, !artworkData.isEmpty {
            appended.append(
                buildMatroskaAttachmentsElement(
                    artworkData: artworkData,
                    isPng: artworkIsPng,
                    preserving: preservedNonCoverAttachments
                )
            )
        }

        let newSegmentBodyCount = preservedBody.count + appended.count
        var output = Data()
        output.reserveCapacity(segment.start + 12 + newSegmentBodyCount + (bytes.count - segment.dataEnd))

        // Everything before the Segment element (EBML header).
        if segment.start > 0 {
            output.append(contentsOf: bytes[0..<segment.start])
        }

        // Segment ID (`0x18538067`) + Segment size VINT.
        output.append(contentsOf: encodeEBMLID(MatroskaID.segment))
        if segment.isUnknownSize {
            output.append(contentsOf: [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        } else {
            output.append(contentsOf: encodeVINTSize(UInt64(newSegmentBodyCount), minWidth: segment.sizeFieldLength))
        }

        output.append(preservedBody)
        output.append(appended)

        if segment.dataEnd < bytes.count {
            output.append(contentsOf: bytes[segment.dataEnd..<bytes.count])
        }
        return output
    }

    // MARK: - Private EBML Parsing

    /// Resolves the true end offset of a Level-1 Segment child, scanning forward for the next
    /// known Level-1 element ID when the child uses an unknown VINT size (e.g. live/streamed Clusters).
    private static func resolvedLevel1End(for child: EBMLElement, in bytes: [UInt8], segmentEnd: Int) -> Int {
        guard child.isUnknownSize else { return child.dataEnd }
        var scan = child.dataStart
        let scanLimit = max(child.dataStart, segmentEnd - 5)
        while scan <= scanLimit {
            let b0 = bytes[scan]
            // All known Matroska Level-1 IDs are 4-byte IDs with leading byte 0x10..0x1F.
            if (b0 & 0xF0) == 0x10 {
                let candidateID = UInt32(b0) << 24
                    | UInt32(bytes[scan + 1]) << 16
                    | UInt32(bytes[scan + 2]) << 8
                    | UInt32(bytes[scan + 3])
                if MatroskaID.knownLevel1IDs.contains(candidateID),
                   let (_, sizeLen, isUnknown) = readVINTSize(bytes, at: scan + 4, limit: segmentEnd) {
                    if isUnknown {
                        return scan
                    }
                    if let elem = readEBMLElement(bytes, at: scan, limit: segmentEnd),
                       elem.dataStart == scan + 4 + sizeLen,
                       elem.dataEnd <= segmentEnd {
                        return scan
                    }
                }
            }
            scan += 1
        }
        return segmentEnd
    }

    /// Builds a Matroska `Void` (`0xEC`) element of exact `totalLength` bytes (>= 2) for offset-preserving replacement.
    private static func makeMatroskaVoidElement(totalLength: Int) -> Data? {
        guard totalLength >= 2 else { return nil }
        for width in 1...8 {
            let bodyLen = totalLength - 1 - width
            guard bodyLen >= 0 else { continue }
            let maxBody = (UInt64(1) << UInt64(7 * width)) - 2
            if UInt64(bodyLen) <= maxBody {
                var out = Data()
                out.reserveCapacity(totalLength)
                out.append(0xEC)
                out.append(contentsOf: encodeVINTSize(UInt64(bodyLen), minWidth: width))
                if bodyLen > 0 {
                    out.append(Data(repeating: 0x00, count: bodyLen))
                }
                return out
            }
        }
        return nil
    }

    private static func locateMatroskaSegment(in bytes: [UInt8]) -> EBMLElement? {
        guard bytes.count >= 12 else { return nil }
        guard let ebml = readEBMLElement(bytes, at: 0, limit: bytes.count),
              ebml.id == MatroskaID.ebmlHeader else {
            return nil
        }
        var pos = ebml.dataEnd
        while pos < bytes.count {
            guard let elem = readEBMLElement(bytes, at: pos, limit: bytes.count) else { return nil }
            if elem.id == MatroskaID.segment {
                return elem
            }
            if elem.dataEnd <= pos { return nil }
            pos = elem.dataEnd
        }
        return nil
    }

    private static func readEBMLElement(_ bytes: [UInt8], at offset: Int, limit: Int) -> EBMLElement? {
        guard offset < limit else { return nil }
        guard let (id, idLen) = readEBMLID(bytes, at: offset, limit: limit) else { return nil }
        let sizePos = offset + idLen
        guard let (sizeValue, sizeLen, isUnknown) = readVINTSize(bytes, at: sizePos, limit: limit) else {
            return nil
        }
        let dataStart = sizePos + sizeLen
        let dataEnd: Int
        if isUnknown {
            dataEnd = limit
        } else {
            guard sizeValue <= UInt64(limit - dataStart) else { return nil }
            dataEnd = dataStart + Int(sizeValue)
        }
        return EBMLElement(
            id: id,
            start: offset,
            dataStart: dataStart,
            dataEnd: dataEnd,
            sizeFieldLength: sizeLen,
            isUnknownSize: isUnknown
        )
    }

    private static func readEBMLID(_ bytes: [UInt8], at offset: Int, limit: Int) -> (UInt32, Int)? {
        guard offset < limit else { return nil }
        let first = bytes[offset]
        guard first != 0 else { return nil }
        let width: Int
        if (first & 0x80) != 0 { width = 1 }
        else if (first & 0x40) != 0 { width = 2 }
        else if (first & 0x20) != 0 { width = 3 }
        else if (first & 0x10) != 0 { width = 4 }
        else { return nil }
        guard offset + width <= limit else { return nil }
        var id: UInt32 = 0
        for i in 0..<width {
            id = (id << 8) | UInt32(bytes[offset + i])
        }
        return (id, width)
    }

    private static func readVINTSize(_ bytes: [UInt8], at offset: Int, limit: Int) -> (UInt64, Int, Bool)? {
        guard offset < limit else { return nil }
        let first = bytes[offset]
        guard first != 0 else { return nil }
        var mask: UInt8 = 0x80
        var width = 1
        while width <= 8 && (first & mask) == 0 {
            mask >>= 1
            width += 1
        }
        guard width <= 8, offset + width <= limit else { return nil }

        let maskedFirst = UInt64(first & ~mask)
        var value = maskedFirst
        for i in 1..<width {
            value = (value << 8) | UInt64(bytes[offset + i])
        }
        let allOnes = (UInt64(1) << UInt64(7 * width)) - 1
        return (value, width, value == allOnes)
    }

    private static func parseMatroskaTagsElement(
        _ bytes: [UInt8],
        range: Range<Int>,
        into payload: inout AudioTagPayload,
        foundAny: inout Bool
    ) {
        var pos = range.lowerBound
        while pos < range.upperBound {
            guard let tagElem = readEBMLElement(bytes, at: pos, limit: range.upperBound) else { break }
            if tagElem.id == MatroskaID.tag {
                var tPos = tagElem.dataStart
                while tPos < tagElem.dataEnd {
                    guard let sub = readEBMLElement(bytes, at: tPos, limit: tagElem.dataEnd) else { break }
                    if sub.id == MatroskaID.simpleTag {
                        var name = ""
                        var value = ""
                        var sPos = sub.dataStart
                        while sPos < sub.dataEnd {
                            guard let field = readEBMLElement(bytes, at: sPos, limit: sub.dataEnd) else { break }
                            if field.id == MatroskaID.tagName,
                               let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                                name = decoded.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            } else if field.id == MatroskaID.tagString,
                                      let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                                value = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                            if field.dataEnd <= sPos { break }
                            sPos = field.dataEnd
                        }
                        if !name.isEmpty, !value.isEmpty {
                            foundAny = true
                            switch name {
                            case "TITLE": payload.title = value
                            case "ARTIST": if payload.artist.isEmpty { payload.artist = value }
                            case "ALBUM_ARTIST", "ALBUMARTIST": payload.albumArtist = value
                            case "ALBUM": payload.album = value
                            case "DATE_RELEASED", "DATE", "YEAR": if payload.year.isEmpty { payload.year = value }
                            case "PART_NUMBER", "TRACKNUMBER": payload.trackNumber = value
                            case "DISCNUMBER", "DISC_NUMBER": payload.discNumber = value
                            case "GENRE": payload.genre = value
                            case "LYRICS": payload.lyrics = value
                            default: break
                            }
                        }
                    }
                    if sub.dataEnd <= tPos { break }
                    tPos = sub.dataEnd
                }
            }
            if tagElem.dataEnd <= pos { break }
            pos = tagElem.dataEnd
        }
    }

    private static func parseMatroskaAttachmentsElement(_ bytes: [UInt8], range: Range<Int>) -> Data? {
        var pos = range.lowerBound
        while pos < range.upperBound {
            guard let attached = readEBMLElement(bytes, at: pos, limit: range.upperBound) else { break }
            if attached.id == MatroskaID.attachedFile {
                var mime = ""
                var fileData: Data?
                var aPos = attached.dataStart
                while aPos < attached.dataEnd {
                    guard let field = readEBMLElement(bytes, at: aPos, limit: attached.dataEnd) else { break }
                    if field.id == MatroskaID.fileMimeType,
                       let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                        mime = decoded.lowercased()
                    } else if field.id == MatroskaID.fileData, field.dataEnd > field.dataStart {
                        fileData = Data(bytes[field.dataStart..<field.dataEnd])
                    }
                    if field.dataEnd <= aPos { break }
                    aPos = field.dataEnd
                }
                if let fileData, mime.isEmpty || mime.hasPrefix("image/") {
                    return fileData
                }
            }
            if attached.dataEnd <= pos { break }
            pos = attached.dataEnd
        }
        return nil
    }

    private static func extractUnmanagedMatroskaSimpleTags(
        _ bytes: [UInt8],
        range: Range<Int>,
        droppingLyrics: Bool
    ) -> [Data] {
        var preserved: [Data] = []
        var pos = range.lowerBound
        while pos < range.upperBound {
            guard let tagElem = readEBMLElement(bytes, at: pos, limit: range.upperBound) else { break }
            if tagElem.id == MatroskaID.tag {
                var tPos = tagElem.dataStart
                while tPos < tagElem.dataEnd {
                    guard let sub = readEBMLElement(bytes, at: tPos, limit: tagElem.dataEnd) else { break }
                    if sub.id == MatroskaID.simpleTag {
                        var name = ""
                        var sPos = sub.dataStart
                        while sPos < sub.dataEnd {
                            guard let field = readEBMLElement(bytes, at: sPos, limit: sub.dataEnd) else { break }
                            if field.id == MatroskaID.tagName,
                               let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                                name = decoded.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            }
                            if field.dataEnd <= sPos { break }
                            sPos = field.dataEnd
                        }
                        let isManaged = managedMatroskaTagNames.contains(name) || (droppingLyrics && name == "LYRICS")
                        if !name.isEmpty, !isManaged {
                            preserved.append(Data(bytes[sub.start..<sub.dataEnd]))
                        }
                    }
                    if sub.dataEnd <= tPos { break }
                    tPos = sub.dataEnd
                }
            }
            if tagElem.dataEnd <= pos { break }
            pos = tagElem.dataEnd
        }
        return preserved
    }

    private static func extractNonCoverMatroskaAttachments(_ bytes: [UInt8], range: Range<Int>) -> [Data] {
        var preserved: [Data] = []
        var pos = range.lowerBound
        while pos < range.upperBound {
            guard let attached = readEBMLElement(bytes, at: pos, limit: range.upperBound) else { break }
            if attached.id == MatroskaID.attachedFile {
                var mime = ""
                var name = ""
                var aPos = attached.dataStart
                while aPos < attached.dataEnd {
                    guard let field = readEBMLElement(bytes, at: aPos, limit: attached.dataEnd) else { break }
                    if field.id == MatroskaID.fileMimeType,
                       let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                        mime = decoded.lowercased()
                    } else if field.id == MatroskaID.fileName,
                              let decoded = String(bytes: bytes[field.dataStart..<field.dataEnd], encoding: .utf8) {
                        name = decoded.lowercased()
                    }
                    if field.dataEnd <= aPos { break }
                    aPos = field.dataEnd
                }
                let isCover = mime.hasPrefix("image/")
                    || name.hasPrefix("cover.")
                    || name.hasPrefix("folder.")
                    || name.hasPrefix("front.")
                if !isCover {
                    preserved.append(Data(bytes[attached.start..<attached.dataEnd]))
                }
            }
            if attached.dataEnd <= pos { break }
            pos = attached.dataEnd
        }
        return preserved
    }

    // MARK: - Private EBML Construction

    private static func buildMatroskaTagsElement(_ tags: AudioTagPayload, preserving unmanagedSimpleTags: [Data] = []) -> Data? {
        let pairs: [(String, String)] = [
            ("TITLE", tags.title),
            ("ARTIST", tags.artist),
            ("ALBUM_ARTIST", tags.albumArtist),
            ("ALBUM", tags.album),
            ("DATE_RELEASED", tags.year),
            ("PART_NUMBER", tags.trackNumber),
            ("DISCNUMBER", tags.discNumber),
            ("GENRE", tags.genre),
            ("LYRICS", tags.lyrics),
        ].filter { !$0.1.isEmpty }
        guard !pairs.isEmpty || !unmanagedSimpleTags.isEmpty else { return nil }

        // TargetTypeValue = 30 (TRACK)
        let targetTypeElem = wrapEBMLElement(id: MatroskaID.targetTypeValue, body: Data([30]))
        let targetsElem = wrapEBMLElement(id: MatroskaID.targets, body: targetTypeElem)

        var tagBody = targetsElem
        for rawSimple in unmanagedSimpleTags {
            tagBody.append(rawSimple)
        }
        for (name, val) in pairs {
            var simpleBody = wrapEBMLElement(id: MatroskaID.tagName, body: Data(name.utf8))
            simpleBody.append(wrapEBMLElement(id: MatroskaID.tagString, body: Data(val.utf8)))
            tagBody.append(wrapEBMLElement(id: MatroskaID.simpleTag, body: simpleBody))
        }
        let tagElem = wrapEBMLElement(id: MatroskaID.tag, body: tagBody)
        return wrapEBMLElement(id: MatroskaID.tags, body: tagElem)
    }

    private static func buildMatroskaAttachmentsElement(
        artworkData: Data,
        isPng: Bool,
        preserving nonCoverAttachments: [Data] = []
    ) -> Data {
        let fileName = isPng ? "cover.png" : "cover.jpg"
        let mimeType = isPng ? "image/png" : "image/jpeg"
        var attachedBody = Data()
        attachedBody.append(wrapEBMLElement(id: MatroskaID.fileDescription, body: Data("Cover Art".utf8)))
        attachedBody.append(wrapEBMLElement(id: MatroskaID.fileName, body: Data(fileName.utf8)))
        attachedBody.append(wrapEBMLElement(id: MatroskaID.fileMimeType, body: Data(mimeType.utf8)))
        attachedBody.append(wrapEBMLElement(id: MatroskaID.fileData, body: artworkData))
        attachedBody.append(wrapEBMLElement(id: MatroskaID.fileUID, body: Data([0x52, 0x43, 0x48, 0x44, 0x00, 0x00, 0x00, 0x01])))
        let attachedElem = wrapEBMLElement(id: MatroskaID.attachedFile, body: attachedBody)

        var attachmentsBody = Data()
        for preserved in nonCoverAttachments {
            attachmentsBody.append(preserved)
        }
        attachmentsBody.append(attachedElem)
        return wrapEBMLElement(id: MatroskaID.attachments, body: attachmentsBody)
    }

    private static func wrapEBMLElement(id: UInt32, body: Data) -> Data {
        var out = Data()
        out.append(contentsOf: encodeEBMLID(id))
        out.append(contentsOf: encodeVINTSize(UInt64(body.count), minWidth: 1))
        out.append(body)
        return out
    }

    private static func encodeEBMLID(_ id: UInt32) -> [UInt8] {
        if id <= 0xFF { return [UInt8(id)] }
        if id <= 0xFFFF { return [UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)] }
        if id <= 0xFF_FFFF { return [UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)] }
        return [UInt8((id >> 24) & 0xFF), UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)]
    }

    private static func encodeVINTSize(_ value: UInt64, minWidth: Int) -> [UInt8] {
        var width = max(1, min(8, minWidth))
        while width < 8 {
            let maxRepresentable = (UInt64(1) << UInt64(7 * width)) - 2
            if value <= maxRepresentable { break }
            width += 1
        }
        var out = [UInt8](repeating: 0, count: width)
        var remaining = value
        for i in stride(from: width - 1, through: 0, by: -1) {
            out[i] = UInt8(remaining & 0xFF)
            remaining >>= 8
        }
        let marker = UInt8(0x80 >> (width - 1))
        out[0] |= marker
        return out
    }
}
