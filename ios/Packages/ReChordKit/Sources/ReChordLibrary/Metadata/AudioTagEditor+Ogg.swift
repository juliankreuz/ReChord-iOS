// ReChordLibrary — Pure-Swift Ogg Vorbis & Ogg Opus metadata + cover-art tagger.
// Implements RFC 3533 Ogg page framing/CRC-32/re-pagination, Vorbis (`\x03vorbis`) and
// Opus (`OpusTags`) comment packets, and Xiph `METADATA_BLOCK_PICTURE` base64 cover embedding.
// Preserves all unmanaged comments (including ReplayGain / R128 gains) and every audio packet.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

extension AudioTagEditor {
    // MARK: - Ogg Page Model & CRC-32 (RFC 3533)

    private struct OggPage {
        let version: UInt8
        let headerType: UInt8
        let granulePosition: UInt64
        let serialNumber: UInt32
        let sequenceNumber: UInt32
        let segmentTable: [UInt8]
        let body: [UInt8]
    }

    private enum OggCodecKind {
        case vorbis
        case opus
    }

    /// Standard Ogg CRC-32 lookup table (polynomial 0x04C11DB7, MSB-first, zero init/XOR).
    private static let oggCrcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if (r & 0x8000_0000) != 0 {
                    r = (r << 1) ^ 0x04C1_1DB7
                } else {
                    r <<= 1
                }
            }
            table[i] = r
        }
        return table
    }()

    static func oggCrc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0
        for b in bytes {
            let idx = Int(((crc >> 24) ^ UInt32(b)) & 0xFF)
            crc = (crc << 8) ^ oggCrcTable[idx]
        }
        return crc
    }

    // MARK: - Public Ogg / Opus Read API

    /// Reads Vorbis/Opus comment tags from an `.ogg`, `.oga`, or `.opus` file URL.
    public static func readOggTags(from url: URL) -> AudioTagPayload? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return readOggTags(data)
    }

    /// Reads Vorbis/Opus comment tags from an in-memory Ogg container buffer.
    public static func readOggTags(_ rawData: Data) -> AudioTagPayload? {
        guard let parsed = parseOggCommentPacket(rawData) else { return nil }
        var payload = AudioTagPayload()
        for (rawKey, value) in parsed.comments {
            switch rawKey.uppercased() {
            case "TITLE":
                if payload.title.isEmpty { payload.title = value }
            case "ARTIST":
                if payload.artist.isEmpty { payload.artist = value }
            case "ALBUM":
                if payload.album.isEmpty { payload.album = value }
            case "ALBUMARTIST", "ALBUM_ARTIST":
                if payload.albumArtist.isEmpty { payload.albumArtist = value }
            case "GENRE":
                if payload.genre.isEmpty { payload.genre = value }
            case "DATE":
                payload.year = value
            case "YEAR":
                if payload.year.isEmpty { payload.year = value }
            case "TRACKNUMBER":
                if payload.trackNumber.isEmpty { payload.trackNumber = value }
            case "DISCNUMBER":
                if payload.discNumber.isEmpty { payload.discNumber = value }
            case "LYRICS", "UNSYNCEDLYRICS":
                if payload.lyrics.isEmpty { payload.lyrics = value }
            default:
                break
            }
        }
        return payload
    }

    /// Returns `true` when the Ogg Vorbis/Opus stream contains a valid `METADATA_BLOCK_PICTURE` entry.
    public static func oggContainsArtwork(_ rawData: Data) -> Bool {
        extractOggArtwork(rawData) != nil
    }

    /// Extracts embedded front-cover artwork bytes from a `METADATA_BLOCK_PICTURE` Vorbis/Opus comment.
    public static func extractOggArtwork(_ rawData: Data) -> Data? {
        guard let parsed = parseOggCommentPacket(rawData) else { return nil }
        var fallback: Data?
        for (rawKey, value) in parsed.comments where rawKey.uppercased() == "METADATA_BLOCK_PICTURE" {
            guard let block = Data(base64Encoded: value, options: [.ignoreUnknownCharacters]),
                  let decoded = decodeFlacPictureBlock(block) else {
                continue
            }
            if decoded.pictureType == 3 {
                return decoded.imageData
            }
            if fallback == nil {
                fallback = decoded.imageData
            }
        }
        return fallback
    }

    // MARK: - Public Ogg / Opus Rewrite API

    /// Pure in-memory Ogg Vorbis / Opus tag & `METADATA_BLOCK_PICTURE` cover-art rewriter.
    /// Preserves all unmanaged comments, codec setup headers, audio packets, and recalculates
    /// page sequence numbers and RFC 3533 CRC-32 checksums cleanly.
    public static func rewriteOggTagsAndArtwork(
        _ rawData: Data,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool = false
    ) throws -> Data {
        let bytes = [UInt8](rawData)
        let pages = try parseAllOggPages(bytes)
        guard pages.count >= 2 else {
            throw AudioTagEditorError.malformedContainer("Ogg stream has fewer than two pages.")
        }

        // First packet on page 0 identifies Vorbis vs Opus.
        let page0Packets = splitPacketsOnSinglePage(pages[0])
        guard let idPacket = page0Packets.first,
              let codec = detectOggCodec(idPacket: idPacket) else {
            throw AudioTagEditorError.malformedContainer("Unsupported or invalid Ogg identification header.")
        }

        let serial = pages[0].serialNumber

        // Collect all logical packets from page 1 onward until the comment packet completes.
        // Note: page 1 may also carry subsequent header packets (e.g. Vorbis setup header) in the same page,
        // and those subsequent packets may span onto page 2+.
        var commentPageEndIndex = 1
        var collectedAfterPage0: [[UInt8]] = []
        var currentPacket: [UInt8] = []
        var foundCommentPacket = false

        var pageIdx = 1
        while pageIdx < pages.count {
            let page = pages[pageIdx]
            guard page.serialNumber == serial else {
                throw AudioTagEditorError.malformedContainer("Multiplexed Ogg streams are not supported for safe editing.")
            }
            var bodyOffset = 0
            for lace in page.segmentTable {
                let segLen = Int(lace)
                guard bodyOffset + segLen <= page.body.count else {
                    throw AudioTagEditorError.malformedContainer("Truncated Ogg segment table.")
                }
                if segLen > 0 {
                    currentPacket.append(contentsOf: page.body[bodyOffset..<(bodyOffset + segLen)])
                    bodyOffset += segLen
                }
                if segLen < 255 {
                    collectedAfterPage0.append(currentPacket)
                    currentPacket = []
                    if !foundCommentPacket {
                        foundCommentPacket = true
                    }
                }
            }
            if foundCommentPacket {
                commentPageEndIndex = pageIdx
                if currentPacket.isEmpty {
                    break
                }
            }
            pageIdx += 1
        }

        guard foundCommentPacket, !collectedAfterPage0.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Ogg stream is missing its comment header packet.")
        }

        let originalCommentPacket = collectedAfterPage0[0]
        let parsedComment = try decodeOggCommentPacket(originalCommentPacket, codec: codec)

        var mergedComments: [(String, String)] = []
        if let tags {
            for (key, value) in parsedComment.comments {
                let upper = key.uppercased()
                if managedVorbisKeys.contains(upper) { continue }
                if !tags.lyrics.isEmpty && (upper == "LYRICS" || upper == "UNSYNCEDLYRICS") { continue }
                if artworkData != nil && upper == "METADATA_BLOCK_PICTURE" { continue }
                mergedComments.append((key, value))
            }
            if !tags.title.isEmpty { mergedComments.append(("TITLE", tags.title)) }
            if !tags.artist.isEmpty { mergedComments.append(("ARTIST", tags.artist)) }
            if !tags.album.isEmpty { mergedComments.append(("ALBUM", tags.album)) }
            if !tags.albumArtist.isEmpty { mergedComments.append(("ALBUMARTIST", tags.albumArtist)) }
            if !tags.genre.isEmpty { mergedComments.append(("GENRE", tags.genre)) }
            if !tags.year.isEmpty { mergedComments.append(("DATE", tags.year)) }
            if !tags.trackNumber.isEmpty { mergedComments.append(("TRACKNUMBER", tags.trackNumber)) }
            if !tags.discNumber.isEmpty { mergedComments.append(("DISCNUMBER", tags.discNumber)) }
            if !tags.lyrics.isEmpty { mergedComments.append(("LYRICS", tags.lyrics)) }
        } else {
            for (key, value) in parsedComment.comments {
                if artworkData != nil && key.uppercased() == "METADATA_BLOCK_PICTURE" { continue }
                mergedComments.append((key, value))
            }
        }

        if let artworkData {
            let pictureBlock = encodeFlacPictureBlock(imageData: artworkData, isPng: artworkIsPng)
            mergedComments.append(("METADATA_BLOCK_PICTURE", pictureBlock.base64EncodedString()))
        }

        let rebuiltCommentPacket = encodeOggCommentPacket(
            vendor: parsedComment.vendor,
            comments: mergedComments,
            codec: codec,
            framingBit: parsedComment.vorbisFramingBit
        )

        let lastReplacedGranule = pages[commentPageEndIndex].granulePosition
        let lastReplacedHeaderType = pages[commentPageEndIndex].headerType

        // Build replacement pages for the comment packet + any trailing packets that shared those header pages.
        var replacementPages: [OggPage] = []
        var nextSequence: UInt32 = 1

        let trailingPackets = Array(collectedAfterPage0.dropFirst())
        let commentPages = paginateOggPacket(
            rebuiltCommentPacket,
            serialNumber: serial,
            startingSequence: nextSequence,
            finalGranulePosition: trailingPackets.isEmpty ? lastReplacedGranule : 0,
            isEOSOnFinalPage: trailingPackets.isEmpty && ((lastReplacedHeaderType & 0x04) != 0)
        )
        replacementPages.append(contentsOf: commentPages)
        nextSequence &+= UInt32(commentPages.count)

        for (idx, packet) in trailingPackets.enumerated() {
            let isLastTrailing = (idx == trailingPackets.count - 1)
            let extraPages = paginateOggPacket(
                packet,
                serialNumber: serial,
                startingSequence: nextSequence,
                finalGranulePosition: isLastTrailing ? lastReplacedGranule : 0,
                isEOSOnFinalPage: isLastTrailing && ((lastReplacedHeaderType & 0x04) != 0)
            )
            replacementPages.append(contentsOf: extraPages)
            nextSequence &+= UInt32(extraPages.count)
        }

        // Assemble final stream: page 0 (BOS) + replacement header pages + remaining pages with updated sequence numbers & CRCs.
        var output = Data()
        output.reserveCapacity(rawData.count + (artworkData?.count ?? 0) * 2 + 4096)
        output.append(contentsOf: serializeOggPage(pages[0]))
        for page in replacementPages {
            output.append(contentsOf: serializeOggPage(page))
        }

        var sawPrimaryEOS = (lastReplacedHeaderType & 0x04) != 0
        let remainingStart = commentPageEndIndex + 1
        if remainingStart < pages.count {
            for idx in remainingStart..<pages.count {
                let orig = pages[idx]
                if !sawPrimaryEOS {
                    guard orig.serialNumber == serial else {
                        throw AudioTagEditorError.malformedContainer("Multiplexed Ogg streams are not supported for safe editing.")
                    }
                    let renumbered = OggPage(
                        version: orig.version,
                        headerType: orig.headerType,
                        granulePosition: orig.granulePosition,
                        serialNumber: orig.serialNumber,
                        sequenceNumber: nextSequence,
                        segmentTable: orig.segmentTable,
                        body: orig.body
                    )
                    output.append(contentsOf: serializeOggPage(renumbered))
                    nextSequence &+= 1
                    if (orig.headerType & 0x04) != 0 {
                        sawPrimaryEOS = true
                    }
                } else {
                    // Chained logical bitstream after primary EOS keeps its own serial and sequence numbers intact.
                    output.append(contentsOf: serializeOggPage(orig))
                }
            }
        }
        return output
    }

    // MARK: - FLAC METADATA_BLOCK_PICTURE Block Codec (RFC 7845 / Xiph)

    static func encodeFlacPictureBlock(imageData: Data, isPng: Bool) -> Data {
        let mime = isPng ? "image/png" : "image/jpeg"
        let mimeBytes = Array(mime.utf8)
        let dims = imageDimensions(for: imageData)
        var out = Data()
        out.reserveCapacity(32 + mimeBytes.count + imageData.count)
        oggAppendUInt32BE(3, to: &out) // Picture type 3 = Cover (front)
        oggAppendUInt32BE(UInt32(mimeBytes.count), to: &out)
        out.append(contentsOf: mimeBytes)
        oggAppendUInt32BE(0, to: &out) // Description length
        oggAppendUInt32BE(UInt32(dims.width), to: &out)
        oggAppendUInt32BE(UInt32(dims.height), to: &out)
        oggAppendUInt32BE(24, to: &out) // Color depth
        oggAppendUInt32BE(0, to: &out) // Indexed colors
        oggAppendUInt32BE(UInt32(imageData.count), to: &out)
        out.append(imageData)
        return out
    }

    private static func decodeFlacPictureBlock(_ data: Data) -> (pictureType: UInt32, imageData: Data)? {
        let bytes = [UInt8](data)
        var pos = 0
        guard bytes.count >= 32 else { return nil }
        let pictureType = oggReadUInt32BE(bytes, at: pos); pos += 4
        let mimeLen = Int(oggReadUInt32BE(bytes, at: pos)); pos += 4
        guard mimeLen >= 0, pos + mimeLen + 4 <= bytes.count else { return nil }
        pos += mimeLen
        let descLen = Int(oggReadUInt32BE(bytes, at: pos)); pos += 4
        guard descLen >= 0, pos + descLen + 20 <= bytes.count else { return nil }
        pos += descLen
        pos += 16 // width, height, depth, colors
        let imgLen = Int(oggReadUInt32BE(bytes, at: pos)); pos += 4
        guard imgLen > 0, pos + imgLen <= bytes.count else { return nil }
        return (pictureType, Data(bytes[pos..<(pos + imgLen)]))
    }

    // MARK: - Internal Ogg Parsing & Serialization

    private struct ParsedOggComments {
        let vendor: String
        let comments: [(String, String)]
        let vorbisFramingBit: Bool
    }

    private static func parseOggCommentPacket(_ rawData: Data) -> ParsedOggComments? {
        let bytes = [UInt8](rawData)
        guard let firstPage = parseSingleOggPage(bytes, at: 0) else { return nil }
        let page0Packets = splitPacketsOnSinglePage(firstPage.page)
        guard let idPacket = page0Packets.first,
              let codec = detectOggCodec(idPacket: idPacket) else {
            return nil
        }
        var offset = firstPage.nextOffset
        var packet: [UInt8] = []
        var pagesVisited = 0
        while offset < bytes.count && pagesVisited < 512 {
            pagesVisited += 1
            guard let next = parseSingleOggPage(bytes, at: offset) else { return nil }
            offset = next.nextOffset
            var bodyPos = 0
            for lace in next.page.segmentTable {
                let len = Int(lace)
                guard bodyPos + len <= next.page.body.count else { return nil }
                if len > 0 {
                    packet.append(contentsOf: next.page.body[bodyPos..<(bodyPos + len)])
                    bodyPos += len
                }
                if len < 255 {
                    return try? decodeOggCommentPacket(packet, codec: codec)
                }
            }
        }
        return nil
    }

    private static func detectOggCodec(idPacket: [UInt8]) -> OggCodecKind? {
        if idPacket.count >= 8,
           idPacket[0] == 0x4F, idPacket[1] == 0x70, idPacket[2] == 0x75, idPacket[3] == 0x73,
           idPacket[4] == 0x48, idPacket[5] == 0x65, idPacket[6] == 0x61, idPacket[7] == 0x64 {
            return .opus // "OpusHead"
        }
        if idPacket.count >= 7,
           idPacket[0] == 0x01,
           idPacket[1] == 0x76, idPacket[2] == 0x6F, idPacket[3] == 0x72,
           idPacket[4] == 0x62, idPacket[5] == 0x69, idPacket[6] == 0x73 {
            return .vorbis // "\x01vorbis"
        }
        return nil
    }

    private static func decodeOggCommentPacket(_ packet: [UInt8], codec: OggCodecKind) throws -> ParsedOggComments {
        let prefixLen: Int
        switch codec {
        case .opus:
            guard packet.count >= 16,
                  Array(packet[0..<8]) == Array("OpusTags".utf8) else {
                throw AudioTagEditorError.malformedContainer("Invalid OpusTags comment packet.")
            }
            prefixLen = 8
        case .vorbis:
            guard packet.count >= 15,
                  packet[0] == 0x03,
                  Array(packet[1..<7]) == Array("vorbis".utf8) else {
                throw AudioTagEditorError.malformedContainer("Invalid Vorbis comment packet.")
            }
            prefixLen = 7
        }

        var pos = prefixLen
        guard pos + 4 <= packet.count else {
            throw AudioTagEditorError.malformedContainer("Truncated Ogg vendor length.")
        }
        let vendorLen = Int(oggReadUInt32LE(packet, at: pos)); pos += 4
        guard vendorLen >= 0, pos + vendorLen + 4 <= packet.count else {
            throw AudioTagEditorError.malformedContainer("Truncated Ogg vendor string.")
        }
        let vendor = String(bytes: packet[pos..<(pos + vendorLen)], encoding: .utf8) ?? ""
        pos += vendorLen

        let count = Int(oggReadUInt32LE(packet, at: pos)); pos += 4
        guard count >= 0, count <= 100_000 else {
            throw AudioTagEditorError.malformedContainer("Implausible Ogg comment entry count.")
        }
        var comments: [(String, String)] = []
        comments.reserveCapacity(min(count, 64))
        for _ in 0..<count {
            guard pos + 4 <= packet.count else {
                throw AudioTagEditorError.malformedContainer("Truncated Ogg comment length.")
            }
            let len = Int(oggReadUInt32LE(packet, at: pos)); pos += 4
            guard len >= 0, pos + len <= packet.count else {
                throw AudioTagEditorError.malformedContainer("Truncated Ogg comment payload.")
            }
            if let str = String(bytes: packet[pos..<(pos + len)], encoding: .utf8),
               let eq = str.firstIndex(of: "=") {
                let key = String(str[..<eq])
                let val = String(str[str.index(after: eq)...])
                comments.append((key, val))
            }
            pos += len
        }
        let framingBit = (codec == .vorbis) && (pos < packet.count ? (packet[pos] & 0x01) != 0 : true)
        return ParsedOggComments(vendor: vendor, comments: comments, vorbisFramingBit: framingBit)
    }

    private static func encodeOggCommentPacket(
        vendor: String,
        comments: [(String, String)],
        codec: OggCodecKind,
        framingBit: Bool
    ) -> [UInt8] {
        var out: [UInt8] = []
        switch codec {
        case .opus:
            out.append(contentsOf: Array("OpusTags".utf8))
        case .vorbis:
            out.append(0x03)
            out.append(contentsOf: Array("vorbis".utf8))
        }
        let vendorBytes = Array(vendor.utf8)
        oggAppendUInt32LE(UInt32(vendorBytes.count), to: &out)
        out.append(contentsOf: vendorBytes)
        oggAppendUInt32LE(UInt32(comments.count), to: &out)
        for (key, value) in comments {
            let entry = Array("\(key)=\(value)".utf8)
            oggAppendUInt32LE(UInt32(entry.count), to: &out)
            out.append(contentsOf: entry)
        }
        if codec == .vorbis {
            out.append(framingBit ? 0x01 : 0x00)
        }
        return out
    }

    private static func parseAllOggPages(_ bytes: [UInt8]) throws -> [OggPage] {
        var pages: [OggPage] = []
        var offset = 0
        while offset < bytes.count {
            guard let parsed = parseSingleOggPage(bytes, at: offset) else {
                throw AudioTagEditorError.malformedContainer("Invalid Ogg page header at byte offset \(offset).")
            }
            pages.append(parsed.page)
            offset = parsed.nextOffset
        }
        return pages
    }

    private static func parseSingleOggPage(_ bytes: [UInt8], at offset: Int) -> (page: OggPage, nextOffset: Int)? {
        guard offset + 27 <= bytes.count else { return nil }
        guard bytes[offset] == 0x4F, bytes[offset + 1] == 0x67,
              bytes[offset + 2] == 0x67, bytes[offset + 3] == 0x53 else {
            return nil // "OggS"
        }
        let version = bytes[offset + 4]
        guard version == 0 else { return nil }
        let headerType = bytes[offset + 5]
        let granule = oggReadUInt64LE(bytes, at: offset + 6)
        let serial = oggReadUInt32LE(bytes, at: offset + 14)
        let sequence = oggReadUInt32LE(bytes, at: offset + 18)
        let numSegments = Int(bytes[offset + 26])
        let segTableStart = offset + 27
        let bodyStart = segTableStart + numSegments
        guard bodyStart <= bytes.count else { return nil }
        let segmentTable = Array(bytes[segTableStart..<bodyStart])
        var bodyLen = 0
        for lace in segmentTable { bodyLen += Int(lace) }
        let pageEnd = bodyStart + bodyLen
        guard pageEnd <= bytes.count else { return nil }
        let body = Array(bytes[bodyStart..<pageEnd])
        let page = OggPage(
            version: version,
            headerType: headerType,
            granulePosition: granule,
            serialNumber: serial,
            sequenceNumber: sequence,
            segmentTable: segmentTable,
            body: body
        )
        return (page, pageEnd)
    }

    private static func splitPacketsOnSinglePage(_ page: OggPage) -> [[UInt8]] {
        var packets: [[UInt8]] = []
        var current: [UInt8] = []
        var pos = 0
        for lace in page.segmentTable {
            let len = Int(lace)
            guard pos + len <= page.body.count else { break }
            if len > 0 {
                current.append(contentsOf: page.body[pos..<(pos + len)])
                pos += len
            }
            if len < 255 {
                packets.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            packets.append(current)
        }
        return packets
    }

    private static func paginateOggPacket(
        _ packet: [UInt8],
        serialNumber: UInt32,
        startingSequence: UInt32,
        finalGranulePosition: UInt64,
        isEOSOnFinalPage: Bool
    ) -> [OggPage] {
        var segments: [UInt8] = []
        var remaining = packet.count
        while remaining >= 255 {
            segments.append(255)
            remaining -= 255
        }
        segments.append(UInt8(remaining))

        var pages: [OggPage] = []
        var segOffset = 0
        var bodyOffset = 0
        var seq = startingSequence
        var isFirstPage = true

        while segOffset < segments.count {
            let chunkCount = min(255, segments.count - segOffset)
            let chunkSegs = Array(segments[segOffset..<(segOffset + chunkCount)])
            let isLastPage = (segOffset + chunkCount) >= segments.count
            var chunkBodyLen = 0
            for lace in chunkSegs { chunkBodyLen += Int(lace) }
            let chunkBody = Array(packet[bodyOffset..<(bodyOffset + chunkBodyLen)])

            var headerType: UInt8 = 0
            if !isFirstPage { headerType |= 0x01 } // continued packet
            if isLastPage && isEOSOnFinalPage { headerType |= 0x04 } // EOS
            let granule: UInt64 = isLastPage ? finalGranulePosition : UInt64.max

            pages.append(OggPage(
                version: 0,
                headerType: headerType,
                granulePosition: granule,
                serialNumber: serialNumber,
                sequenceNumber: seq,
                segmentTable: chunkSegs,
                body: chunkBody
            ))
            segOffset += chunkCount
            bodyOffset += chunkBodyLen
            seq &+= 1
            isFirstPage = false
        }
        return pages
    }

    private static func serializeOggPage(_ page: OggPage) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(27 + page.segmentTable.count + page.body.count)
        bytes.append(contentsOf: [0x4F, 0x67, 0x67, 0x53]) // "OggS"
        bytes.append(page.version)
        bytes.append(page.headerType)
        oggAppendUInt64LE(page.granulePosition, to: &bytes)
        oggAppendUInt32LE(page.serialNumber, to: &bytes)
        oggAppendUInt32LE(page.sequenceNumber, to: &bytes)
        bytes.append(contentsOf: [0, 0, 0, 0]) // CRC placeholder
        bytes.append(UInt8(page.segmentTable.count))
        bytes.append(contentsOf: page.segmentTable)
        bytes.append(contentsOf: page.body)
        let crc = oggCrc32(bytes)
        bytes[22] = UInt8(crc & 0xFF)
        bytes[23] = UInt8((crc >> 8) & 0xFF)
        bytes[24] = UInt8((crc >> 16) & 0xFF)
        bytes[25] = UInt8((crc >> 24) & 0xFF)
        return bytes
    }

    private static func oggReadUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func oggReadUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(oggReadUInt32LE(bytes, at: offset))
            | (UInt64(oggReadUInt32LE(bytes, at: offset + 4)) << 32)
    }

    private static func oggReadUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func oggAppendUInt32LE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }

    private static func oggAppendUInt64LE(_ value: UInt64, to bytes: inout [UInt8]) {
        oggAppendUInt32LE(UInt32(value & 0xFFFF_FFFF), to: &bytes)
        oggAppendUInt32LE(UInt32((value >> 32) & 0xFFFF_FFFF), to: &bytes)
    }

    private static func oggAppendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
}
