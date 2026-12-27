// ProgressiveLosslessStream — URLSessionDataDelegate, buffering/probing, CoreAudio callbacks & LRU eviction.
import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

extension ProgressiveLosslessStream {
    // MARK: - URLSessionDataDelegate

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let fromURL = task.currentRequest?.url ?? task.originalRequest?.url,
              let toURL = request.url,
              let fromScheme = fromURL.scheme?.lowercased(),
              let toScheme = toURL.scheme?.lowercased(),
              let fromHost = fromURL.host?.lowercased(),
              let toHost = toURL.host?.lowercased() else {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        let fromPort = fromURL.port ?? (fromScheme == "https" ? 443 : 80)
        let toPort = toURL.port ?? (toScheme == "https" ? 443 : 80)
        if fromScheme != toScheme || fromHost != toHost || fromPort != toPort {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            condition.lock()
            httpStatusCode = http.statusCode
            responseContentType = http.value(forHTTPHeaderField: "Content-Type")
            if http.expectedContentLength > 0 {
                expectedTotalBytes = http.expectedContentLength
            }
            if !(200...299).contains(http.statusCode) {
                streamError = RemoteLosslessStreamError.httpStatus(http.statusCode)
                isFinished = true
                condition.broadcast()
                condition.unlock()
                completionHandler(.cancel)
                return
            }
            if expectedTotalBytes > maxDownloadBytes {
                streamError = RemoteLosslessStreamError.fileIOFailed("Stream exceeds maximum download limit.")
                isFinished = true
                condition.broadcast()
                condition.unlock()
                completionHandler(.cancel)
                return
            }
            condition.broadcast()
            condition.unlock()
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        condition.lock()
        if isCancelled || writeFd < 0 {
            condition.unlock()
            return
        }
        if receivedBytes + Int64(data.count) > maxDownloadBytes {
            streamError = RemoteLosslessStreamError.fileIOFailed("Stream exceeded maximum download limit.")
            isFinished = true
            close(writeFd)
            writeFd = -1
            condition.broadcast()
            condition.unlock()
            dataTask.cancel()
            return
        }
        let fd = writeFd
        condition.unlock()

        var totalWritten = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while totalWritten < data.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 {
                    break
                }
                totalWritten += n
            }
        }

        var taskToCancel: URLSessionDataTask?
        condition.lock()
        if totalWritten == data.count {
            receivedBytes += Int64(totalWritten)
        } else if !isCancelled {
            streamError = RemoteLosslessStreamError.fileIOFailed("Short write to stream cache.")
            isFinished = true
            if writeFd >= 0 {
                close(writeFd)
                writeFd = -1
            }
            taskToCancel = dataTask
        }
        condition.broadcast()
        condition.unlock()
        taskToCancel?.cancel()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        if writeFd >= 0 {
            close(writeFd)
            writeFd = -1
        }
        if let error, !isCancelled {
            if streamError == nil {
                streamError = error
            }
        }
        if streamError == nil && !isCancelled && expectedTotalBytes > 0 && receivedBytes != expectedTotalBytes {
            streamError = RemoteLosslessStreamError.fileIOFailed("Truncated stream download (\(receivedBytes)/\(expectedTotalBytes) bytes).")
        }
        let isCompleteValid = (
            streamError == nil
            && !isCancelled
            && receivedBytes > 0
            && (expectedTotalBytes <= 0 || receivedBytes == expectedTotalBytes)
        )
        isFinished = true
        let shouldPromote = isCompleteValid && headerVerified && !didMoveToFinalCache
        let shouldDeletePart = (!isCompleteValid || isCancelled) && !didMoveToFinalCache
        if shouldPromote {
            didMoveToFinalCache = true
        }
        self.dataTask = nil
        self.session = nil
        self.isDownloadSuspended = false
        condition.broadcast()
        condition.unlock()

        if shouldPromote {
            promotePartFileToCache()
        } else if shouldDeletePart {
            try? FileManager.default.removeItem(at: partFileURL)
        }

        session.finishTasksAndInvalidate()
    }

    func promotePartFileToCache() {
        // Atomically promote finished .part file into bounded LRU cache; open readFd follows inode seamlessly.
        try? FileManager.default.removeItem(at: finalCacheURL)
        try? FileManager.default.moveItem(at: partFileURL, to: finalCacheURL)
        Self.evictCacheIfNeeded(in: cacheDirectory)
    }

    // MARK: - Internal Buffering & Probing

    func waitForInitialBuffer(minBytes: Int64, timeoutSeconds: Double) throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        condition.lock()
        defer { condition.unlock() }

        while !isCancelled && streamError == nil && !isFinished && receivedBytes < minBytes {
            if Date() >= deadline {
                if receivedBytes >= 8192 {
                    break
                }
                throw RemoteLosslessStreamError.timeout
            }
            condition.wait(until: min(deadline, Date().addingTimeInterval(0.05)))
        }
        if isCancelled {
            throw RemoteLosslessStreamError.cancelled
        }
        if let err = streamError {
            throw err
        }
        if receivedBytes < 64 {
            throw RemoteLosslessStreamError.nonAudioPayload("empty stream")
        }
    }

    func probePreparedHeader() throws -> PreparedLosslessStreamInfo {
        condition.lock()
        let fd = readFd
        let ct = responseContentType
        let available = Int(min(65_536, receivedBytes))
        condition.unlock()

        guard fd >= 0, available >= 16 else {
            throw RemoteLosslessStreamError.nonAudioPayload("unreadable buffer")
        }

        var headerBytes = [UInt8](repeating: 0, count: available)
        let n = headerBytes.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Self.preadRetry(fd: fd, buffer: base, count: available, offset: 0)
        }
        guard n >= 16 else {
            throw RemoteLosslessStreamError.nonAudioPayload("short header")
        }
        let probed = StreamFormatProbe.probe(data: Data(headerBytes.prefix(n)), contentType: ct, url: sourceURL)
        guard let probed else {
            throw RemoteLosslessStreamError.nonAudioPayload(ct ?? "unrecognized bytes")
        }

        // Verify CoreAudio can actually open & parse the stream header right now!
        let typeHint = Self.audioFileTypeHint(forCodec: probed.codecName, url: sourceURL)
        let readContext = CoreAudioReadContext(stream: self, shouldAbort: { false })
        let rawContext = Unmanaged.passRetained(readContext).toOpaque()
        defer { Unmanaged<CoreAudioReadContext>.fromOpaque(rawContext).release() }
        var audioFileID: AudioFileID?
        let openStatus = AudioFileOpenWithCallbacks(
            rawContext,
            Self.coreAudioReadProc,
            nil,
            Self.coreAudioGetSizeProc,
            nil,
            typeHint,
            &audioFileID
        )
        guard openStatus == noErr, let fileID = audioFileID else {
            throw RemoteLosslessStreamError.coreAudioOpenFailed(openStatus)
        }
        defer { AudioFileClose(fileID) }

        var extFile: ExtAudioFileRef?
        let wrapStatus = ExtAudioFileWrapAudioFileID(fileID, false, &extFile)
        guard wrapStatus == noErr, let extAudioFile = extFile else {
            throw RemoteLosslessStreamError.coreAudioFormatFailed(wrapStatus)
        }
        defer { ExtAudioFileDispose(extAudioFile) }

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ExtAudioFileGetProperty(extAudioFile, kExtAudioFileProperty_FileDataFormat, &asbdSize, &asbd)

        var fileFrames: Int64 = 0
        var framesSize = UInt32(MemoryLayout<Int64>.size)
        ExtAudioFileGetProperty(extAudioFile, kExtAudioFileProperty_FileLengthFrames, &framesSize, &fileFrames)

        let safeAsbdRate: Int = (asbd.mSampleRate.isFinite && asbd.mSampleRate >= 8_000 && asbd.mSampleRate <= 1_536_000)
            ? ReChordSafeMath.safeRoundedInt(asbd.mSampleRate, min: 8_000, max: 1_536_000, default: 44_100)
            : 44_100
        let sr = probed.sampleRateHz ?? safeAsbdRate
        let ch = probed.channelCount ?? (asbd.mChannelsPerFrame > 0 ? Int(asbd.mChannelsPerFrame) : 2)
        let bits = probed.bitDepth ?? (asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : 16)
        let duration: Double? = (fileFrames > 0 && sr > 0) ? (Double(fileFrames) / Double(sr)) : nil

        Self.logger.notice("CoreAudio verified stream: \(probed.codecName, privacy: .public) \(bits, privacy: .public)-bit / \(sr, privacy: .public) Hz (\(ch, privacy: .public)ch)")

        condition.lock()
        self.headerVerified = true
        let promoteNow = (
            self.isFinished
            && self.streamError == nil
            && !self.isCancelled
            && !self.didMoveToFinalCache
            && self.receivedBytes > 0
            && (self.expectedTotalBytes <= 0 || self.receivedBytes == self.expectedTotalBytes)
        )
        if promoteNow {
            self.didMoveToFinalCache = true
        }
        condition.unlock()
        if promoteNow {
            promotePartFileToCache()
        }

        return PreparedLosslessStreamInfo(
            codecName: probed.codecName,
            sampleRateHz: sr,
            bitDepth: bits,
            channelCount: ch,
            durationSeconds: duration,
            isLossless: probed.isLossless,
            isDolbyAtmos: probed.isDolbyAtmos,
            totalFileFrames: fileFrames > 0 ? fileFrames : nil
        )
    }

    func effectiveFileTypeHint() -> AudioFileTypeID {
        condition.lock()
        let fd = readFd
        let ct = responseContentType
        let available = Int(min(4096, receivedBytes))
        condition.unlock()
        if fd >= 0, available >= 12 {
            var bytes = [UInt8](repeating: 0, count: available)
            let n = bytes.withUnsafeMutableBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return Self.preadRetry(fd: fd, buffer: base, count: available, offset: 0)
            }
            if n >= 12, let probed = StreamFormatProbe.probe(data: Data(bytes.prefix(n)), contentType: ct, url: sourceURL) {
                return Self.audioFileTypeHint(forCodec: probed.codecName, url: sourceURL)
            }
        }
        return fileTypeHint
    }

    func checkCancelled() -> Bool {
        condition.lock()
        let c = isCancelled
        condition.unlock()
        return c
    }

    func currentStreamError() -> Error? {
        condition.lock()
        let err = streamError
        condition.unlock()
        return err
    }

    static func preadRetry(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int, offset: off_t) -> Int {
        while true {
            let n = pread(fd, buffer, count, offset)
            if n < 0 && errno == EINTR { continue }
            return n
        }
    }

    func closeFileDescriptors() {
        condition.lock()
        if writeFd >= 0 {
            close(writeFd)
            writeFd = -1
        }
        if readFd >= 0 {
            close(readFd)
            readFd = -1
        }
        condition.unlock()
    }

    // MARK: - CoreAudio C Callbacks

    final class CoreAudioReadContext {
        let stream: ProgressiveLosslessStream
        let shouldAbort: () -> Bool

        init(stream: ProgressiveLosslessStream, shouldAbort: @escaping () -> Bool) {
            self.stream = stream
            self.shouldAbort = shouldAbort
        }
    }

    static let coreAudioReadProc: AudioFile_ReadProc = { clientData, inPosition, requestCount, buffer, actualCount in
        let ctx = Unmanaged<CoreAudioReadContext>.fromOpaque(clientData).takeUnretainedValue()
        return ctx.stream.handleCoreAudioRead(
            position: inPosition,
            requestCount: requestCount,
            buffer: buffer,
            actualCount: actualCount,
            shouldAbort: ctx.shouldAbort
        )
    }

    static let coreAudioGetSizeProc: AudioFile_GetSizeProc = { clientData in
        let ctx = Unmanaged<CoreAudioReadContext>.fromOpaque(clientData).takeUnretainedValue()
        return ctx.stream.handleCoreAudioGetSize()
    }

    func handleCoreAudioRead(
        position: Int64,
        requestCount: UInt32,
        buffer: UnsafeMutableRawPointer,
        actualCount: UnsafeMutablePointer<UInt32>,
        shouldAbort: () -> Bool
    ) -> OSStatus {
        guard position >= 0 else {
            actualCount.pointee = 0
            return kAudioFilePositionError
        }
        let wantedEnd = position + Int64(requestCount)

        condition.lock()
        var lastProgressBytes = receivedBytes
        var stallDeadline = Date().addingTimeInterval(15.0)
        while !isCancelled && !shouldAbort() && streamError == nil && !isFinished && receivedBytes < wantedEnd {
            if isDownloadSuspended {
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if receivedBytes > lastProgressBytes {
                lastProgressBytes = receivedBytes
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if Date() >= stallDeadline {
                streamError = RemoteLosslessStreamError.timeout
                break
            }
            condition.wait(until: Date().addingTimeInterval(0.05))
        }
        if isCancelled || shouldAbort() {
            condition.unlock()
            actualCount.pointee = 0
            return kAudioFileOperationNotSupportedError
        }
        if streamError != nil && position >= receivedBytes {
            condition.unlock()
            actualCount.pointee = 0
            return kAudioFileUnspecifiedError
        }
        let available = max(Int64(0), receivedBytes - position)
        let toRead = Int(min(Int64(requestCount), available))
        let fd = readFd
        condition.unlock()

        if toRead <= 0 || fd < 0 {
            actualCount.pointee = 0
            return noErr
        }

        let n = Self.preadRetry(fd: fd, buffer: buffer, count: toRead, offset: off_t(position))
        if n < 0 {
            actualCount.pointee = 0
            return kAudioFileUnspecifiedError
        }
        actualCount.pointee = UInt32(n)
        return noErr
    }

    func handleCoreAudioGetSize() -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        if isFinished {
            return receivedBytes
        }
        if expectedTotalBytes > 0 {
            return expectedTotalBytes
        }
        // Unknown Content-Length while still streaming: report generous virtual ceiling until EOF.
        return max(receivedBytes + 1_048_576, 64 * 1024 * 1024)
    }

    // MARK: - Helpers & LRU Cache Eviction

    public static func supportsCoreAudioStreaming(codecName: String) -> Bool {
        let lower = codecName.lowercased()
        return lower.contains("flac")
            || lower.contains("alac")
            || lower.contains("wav")
            || lower.contains("aiff")
            || lower.contains("pcm")
    }

    static func audioFileTypeHint(forCodec codec: String, url: URL) -> AudioFileTypeID {
        let lower = codec.lowercased()
        if lower.contains("flac") { return kAudioFileFLACType }
        if lower.contains("alac") || lower.contains("aac") { return kAudioFileM4AType }
        if lower.contains("wav") || lower.contains("pcm") { return kAudioFileWAVEType }
        if lower.contains("aif") { return kAudioFileAIFFType }
        if lower.contains("mp3") { return kAudioFileMP3Type }
        switch url.pathExtension.lowercased() {
        case "flac": return kAudioFileFLACType
        case "m4a", "mp4": return kAudioFileM4AType
        case "wav": return kAudioFileWAVEType
        case "aif", "aiff": return kAudioFileAIFFType
        default: return kAudioFileFLACType
        }
    }

    static func fileExtension(forCodec codec: String, url: URL) -> String {
        let lower = codec.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("alac") || lower.contains("aac") { return "m4a" }
        if lower.contains("wav") || lower.contains("pcm") { return "wav" }
        if lower.contains("aif") { return "aiff" }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? "flac" : ext
    }

    static func evictCacheIfNeeded(in directory: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var totalSize: Int64 = 0
        let staleCutoff = Date().addingTimeInterval(-stalePartFileAgeSeconds)
        for u in urls {
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let date = vals?.contentModificationDate ?? .distantPast
            if u.pathExtension.lowercased().hasSuffix("part") {
                if date < staleCutoff {
                    try? fm.removeItem(at: u)
                }
                continue
            }
            let size = Int64(vals?.fileSize ?? 0)
            entries.append((u, size, date))
            totalSize += size
        }

        guard totalSize > maxCacheBytes else { return }
        let sorted = entries.sorted { $0.date < $1.date }
        for item in sorted {
            try? fm.removeItem(at: item.url)
            totalSize -= item.size
            if totalSize <= (maxCacheBytes * 3) / 4 {
                break
            }
        }
    }
}
