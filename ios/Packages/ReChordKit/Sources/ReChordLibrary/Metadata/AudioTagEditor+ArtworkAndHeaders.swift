import AVFoundation
import Foundation
import ImageIO
import ReChordCore

extension AudioTagEditor {
    static func buildUpdatedFlacArtworkHeader(
        _ headerData: Data,
        imageData: Data,
        isPng: Bool = false
    ) throws -> Data {
        let bytes = [UInt8](headerData)
        let flacStart = try locateFlacSignature(in: bytes)

        struct Block {
            let type: UInt8
            let payload: Data
        }

        var blocks: [Block] = []
        var offset = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false

        while offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            let slice = Array(bytes[offset..<(offset + blockLen)])
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            // Replace existing PICTURE (blockType == 6) blocks; preserve everything else verbatim.
            if blockType != 6 {
                blocks.append(Block(type: blockType, payload: Data(slice)))
            }
            offset += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }

        let dims = imageDimensions(for: imageData)
        let mime = Data((isPng ? "image/png" : "image/jpeg").utf8)
        var picturePayload = Data()
        picturePayload.append(contentsOf: encodeUInt32BE(3)) // Picture type 3: Cover (front)
        picturePayload.append(contentsOf: encodeUInt32BE(mime.count))
        picturePayload.append(mime)
        picturePayload.append(contentsOf: encodeUInt32BE(0)) // Empty UTF-8 description
        picturePayload.append(contentsOf: encodeUInt32BE(dims.width))
        picturePayload.append(contentsOf: encodeUInt32BE(dims.height))
        picturePayload.append(contentsOf: encodeUInt32BE(isPng ? 32 : 24)) // Color depth
        picturePayload.append(contentsOf: encodeUInt32BE(0)) // Non-indexed
        picturePayload.append(contentsOf: encodeUInt32BE(imageData.count))
        picturePayload.append(imageData)

        guard picturePayload.count <= 0xFFFFFF else {
            throw AudioTagEditorError.malformedContainer("Picture block exceeds 16 MB FLAC limit.")
        }
        blocks.append(Block(type: 6, payload: picturePayload))

        var output = Data()
        if flacStart > 0 {
            output.append(contentsOf: bytes[0..<flacStart])
        }
        output.append(contentsOf: "fLaC".utf8)
        for (idx, blk) in blocks.enumerated() {
            let isLast = (idx == blocks.count - 1)
            let len = blk.payload.count
            guard len <= 0xFFFFFF else {
                throw AudioTagEditorError.malformedContainer("Metadata block exceeds 16 MB FLAC limit.")
            }
            output.append(blk.type | (isLast ? 0x80 : 0x00))
            output.append(UInt8((len >> 16) & 0xFF))
            output.append(UInt8((len >> 8) & 0xFF))
            output.append(UInt8(len & 0xFF))
            output.append(blk.payload)
        }
        return output
    }

    static func buildUpdatedID3ArtworkHeader(
        _ existingHeaderData: Data,
        imageData: Data,
        isPng: Bool = false
    ) throws -> Data {
        let bytes = [UInt8](existingHeaderData)
        var targetVersion: UInt8 = 4
        var preservedFrames = Data()

        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let version = bytes[3]
            let flags = bytes[5]
            guard version == 3 || version == 4 else {
                throw AudioTagEditorError.unsupportedFormat("ID3v2.\(version)")
            }
            guard (flags & 0x80) == 0 else {
                throw AudioTagEditorError.malformedContainer("Unsynchronised ID3v2 tags are not supported for safe editing.")
            }
            targetVersion = version

            let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
            guard 10 + tagSize + footerLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header.")
            }
            let end = 10 + tagSize
            var offset = 10

            if (flags & 0x40) != 0 {
                guard offset + 4 <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 extended header.")
                }
                if version == 4 {
                    let extSize = decodeSynchsafe(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                    guard extSize >= 6, offset + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.4 extended header.")
                    }
                    offset += extSize
                } else {
                    let extSize = readUInt32BE(bytes, at: offset)
                    guard extSize >= 0, offset + 4 + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.3 extended header.")
                    }
                    offset += 4 + extSize
                }
            }

            while offset + 10 <= end {
                if bytes[offset] == 0x00 { break }
                guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                      isValidID3FrameID(frameId) else {
                    throw AudioTagEditorError.malformedContainer("Unrecognized ID3v2 frame header while preserving frames.")
                }
                let frameSize = (version == 4)
                    ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                    : readUInt32BE(bytes, at: offset + 4)
                let frameTotal = 10 + frameSize
                guard frameSize > 0, offset + frameTotal <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 frame \(frameId).")
                }
                // Replace existing APIC frames; preserve all other frames verbatim.
                if frameId != "APIC" {
                    preservedFrames.append(contentsOf: bytes[offset..<(offset + frameTotal)])
                }
                offset += frameTotal
            }
        }

        // APIC payload: encoding(0x00 ISO-8859-1) + mime + \0 + pictureType(0x03 front cover) + \0 + imageData
        var apicPayload = Data([0x00])
        apicPayload.append(contentsOf: (isPng ? "image/png" : "image/jpeg").utf8)
        apicPayload.append(0x00)
        apicPayload.append(0x03)
        apicPayload.append(0x00)
        apicPayload.append(imageData)

        var frames = preservedFrames
        frames.append(contentsOf: "APIC".utf8)
        if targetVersion == 4 {
            frames.append(contentsOf: encodeSynchsafe(apicPayload.count))
        } else {
            frames.append(contentsOf: encodeUInt32BE(apicPayload.count))
        }
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(apicPayload)

        guard frames.count <= 0x0FFFFFFF else {
            throw AudioTagEditorError.malformedContainer("ID3v2 tag exceeds 256 MiB synchsafe limit.")
        }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [targetVersion, 0x00, 0x00])
        output.append(contentsOf: encodeSynchsafe(frames.count))
        output.append(frames)
        return output
    }

    static func flacHeaderContainsPicture(_ headerData: Data) -> Bool {
        let bytes = [UInt8](headerData)
        guard let flacStart = try? locateFlacSignature(in: bytes) else { return false }
        var offset = flacStart + 4
        while offset + 4 <= bytes.count {
            let isLast = (bytes[offset] & 0x80) != 0
            let blockType = bytes[offset] & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else { return false }
            if blockType == 6 && blockLen > 32 { return true }
            offset += blockLen
            if isLast { break }
        }
        return false
    }

    static func id3HeaderContainsAPIC(_ headerData: Data) -> Bool {
        let bytes = [UInt8](headerData)
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return false }
        let version = bytes[3]
        let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
        let end = min(bytes.count, 10 + tagSize)
        var offset = 10
        while offset + 10 <= end {
            if bytes[offset] == 0x00 { break }
            guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                  isValidID3FrameID(frameId) else { return false }
            let frameSize = (version == 4)
                ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                : readUInt32BE(bytes, at: offset + 4)
            guard frameSize > 0, offset + 10 + frameSize <= end else { return false }
            if frameId == "APIC" { return true }
            offset += 10 + frameSize
        }
        return false
    }

    // MARK: - Streaming Header Section Readers

    static func readFlacHeaderSection(from url: URL) throws -> (headerData: Data, audioOffset: UInt64) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AudioTagEditorError.ioFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileSize >= 8 else {
            throw AudioTagEditorError.malformedContainer("FLAC file is too short.")
        }

        // Support optional prepended ID3v2 header before `fLaC`.
        var flacStart: UInt64 = 0
        if let probe = try? handle.read(upToCount: 10), probe.count == 10 {
            let p = [UInt8](probe)
            if p[0] == 0x49 && p[1] == 0x44 && p[2] == 0x33 { // "ID3"
                let id3Ver = p[3]
                let id3Flags = p[5]
                let id3Size = UInt64(decodeSynchsafe(p[6], p[7], p[8], p[9]))
                let footerLen: UInt64 = (id3Ver == 4 && (id3Flags & 0x10) != 0) ? 10 : 0
                let afterId3 = 10 + id3Size + footerLen
                guard afterId3 + 4 <= fileSize else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 preamble before FLAC.")
                }
                flacStart = afterId3
            }
        }

        try? handle.seek(toOffset: flacStart)
        guard let magic = try? handle.read(upToCount: 4),
              magic.count == 4,
              String(data: magic, encoding: .ascii) == "fLaC" else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }

        var cursor: UInt64 = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false
        var blockCount = 0

        while cursor + 4 <= fileSize && blockCount < 128 {
            blockCount += 1
            try? handle.seek(toOffset: cursor)
            guard let blkHdr = try? handle.read(upToCount: 4), blkHdr.count == 4 else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block header.")
            }
            let b = [UInt8](blkHdr)
            let isLast = (b[0] & 0x80) != 0
            let blockType = b[0] & 0x7F
            let blockLen = UInt64((Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3]))
            cursor += 4
            guard cursor + blockLen <= fileSize else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            cursor += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }
        guard cursor <= UInt64(maxHeaderBufferBytes) else {
            throw AudioTagEditorError.malformedContainer("FLAC metadata header exceeds 64 MiB limit.")
        }

        try? handle.seek(toOffset: 0)
        guard let headerData = try? handle.read(upToCount: Int(cursor)),
              headerData.count == Int(cursor) else {
            throw AudioTagEditorError.ioFailed("Failed to read FLAC metadata header.")
        }
        return (headerData, cursor)
    }

    static func readID3HeaderSection(from url: URL) throws -> (headerData: Data, audioOffset: UInt64) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AudioTagEditorError.ioFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileSize >= 10, let hdr = try? handle.read(upToCount: 10), hdr.count == 10 else {
            return (Data(), 0)
        }
        let b = [UInt8](hdr)
        guard b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 else { // No ID3v2 header yet
            return (Data(), 0)
        }
        let version = b[3]
        let flags = b[5]
        let tagSize = UInt64(decodeSynchsafe(b[6], b[7], b[8], b[9]))
        let footerLen: UInt64 = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
        let totalTagBytes = 10 + tagSize + footerLen
        guard totalTagBytes <= fileSize else {
            throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header exceeds file size.")
        }
        guard totalTagBytes <= UInt64(maxHeaderBufferBytes) else {
            throw AudioTagEditorError.malformedContainer("ID3v2 header exceeds 64 MiB limit.")
        }
        try? handle.seek(toOffset: 0)
        guard let headerData = try? handle.read(upToCount: Int(totalTagBytes)),
              headerData.count == Int(totalTagBytes) else {
            throw AudioTagEditorError.ioFailed("Failed to read ID3v2 header.")
        }
        return (headerData, totalTagBytes)
    }
}
