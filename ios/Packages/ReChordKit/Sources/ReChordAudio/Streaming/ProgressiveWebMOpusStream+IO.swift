// ProgressiveWebMOpusStream — File reader helpers, buffering/header probing & URLSessionDataDelegate.
import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

extension ProgressiveWebMOpusStream {
    // MARK: - Progressive File Reader Helpers

    func readElementHeader(
        at position: Int64,
        shouldCancel: () -> Bool = { false }
    ) -> (id: UInt32, size: UInt64?, payloadOffset: Int64)? {
        guard position >= 0,
              let peek = readAvailableBytes(at: position, maxCount: 16, shouldCancel: shouldCancel),
              !peek.isEmpty else {
            return nil
        }
        guard let (elemId, idLen) = WebMOpusDemuxer.readElementID(from: peek, at: 0),
              let (elemSize, sizeLen) = WebMOpusDemuxer.readVINTSize(from: peek, at: idLen) else {
            return nil
        }
        let (payloadOffset, ov) = position.addingReportingOverflow(Int64(idLen + sizeLen))
        guard !ov else { return nil }
        return (elemId, elemSize, payloadOffset)
    }

    func readExactBytes(
        at position: Int64,
        count: Int,
        shouldCancel: () -> Bool = { false }
    ) -> [UInt8]? {
        guard count > 0 else { return [] }
        guard let buf = readAvailableBytes(at: position, maxCount: count, shouldCancel: shouldCancel),
              buf.count == count else {
            return nil
        }
        return buf
    }

    func readAvailableBytes(
        at position: Int64,
        maxCount: Int,
        shouldCancel: () -> Bool = { false }
    ) -> [UInt8]? {
        guard position >= 0, maxCount > 0 else { return nil }
        let (wantedEnd, ov) = position.addingReportingOverflow(Int64(maxCount))
        guard !ov else { return nil }

        condition.lock()
        var lastProgress = receivedBytes
        var stallDeadline = Date().addingTimeInterval(15.0)
        while !isCancelled && !shouldCancel() && streamError == nil && !isFinished && receivedBytes < wantedEnd {
            if isDownloadSuspended {
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if receivedBytes > lastProgress {
                lastProgress = receivedBytes
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if Date() >= stallDeadline {
                streamError = RemoteLosslessStreamError.timeout
                break
            }
            condition.wait(until: Date().addingTimeInterval(0.04))
        }
        if isCancelled || shouldCancel() {
            condition.unlock()
            return nil
        }
        let available = max(Int64(0), receivedBytes - position)
        let toRead = Int(min(Int64(maxCount), available))
        let fd = readFd
        condition.unlock()

        guard toRead > 0, fd >= 0 else { return nil }
        var out = [UInt8](repeating: 0, count: toRead)
        let n = out.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Self.preadRetry(fd: fd, buffer: base, count: toRead, offset: off_t(position))
        }
        guard n > 0 else { return nil }
        if n < toRead {
            out.removeSubrange(n..<toRead)
        }
        return out
    }

    // MARK: - Buffering & Header Verification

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
        if isCancelled { throw RemoteLosslessStreamError.cancelled }
        if let err = streamError { throw err }
        if receivedBytes < 64 {
            throw RemoteLosslessStreamError.nonAudioPayload("empty WebM Opus stream")
        }
    }

    func probeWebMHeader() throws -> PreparedLosslessStreamInfo {
        condition.lock()
        let fd = readFd
        let available = Int(min(131_072, receivedBytes))
        condition.unlock()

        guard fd >= 0, available >= 32 else {
            throw RemoteLosslessStreamError.nonAudioPayload("short WebM header")
        }
        var headerBytes = [UInt8](repeating: 0, count: available)
        let n = headerBytes.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Self.preadRetry(fd: fd, buffer: base, count: available, offset: 0)
        }
        guard n >= 32,
              let info = WebMOpusDemuxer.parseHeader(from: Data(headerBytes.prefix(n))) else {
            throw RemoteLosslessStreamError.nonAudioPayload("not a valid WebM Opus container")
        }

        // Verify CoreAudio can instantiate the Opus AudioConverter right now before reporting ready.
        _ = try CoreAudioOpusDecoder(
            inputChannels: info.channelCount,
            outputSampleRate: Double(info.sampleRateHz),
            outputGainLinear: info.outputGainLinear
        )

        condition.lock()
        self.parsedHeader = info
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

        Self.logger.notice("CoreAudio verified WebM Opus: \(info.sampleRateHz, privacy: .public) Hz (\(info.channelCount, privacy: .public)ch, preSkip=\(info.preSkipSamples48k, privacy: .public))")

        return PreparedLosslessStreamInfo(
            codecName: "OPUS",
            sampleRateHz: info.sampleRateHz,
            bitDepth: 0,
            channelCount: info.channelCount,
            durationSeconds: info.durationSeconds,
            isLossless: false,
            isDolbyAtmos: false,
            totalFileFrames: nil
        )
    }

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
                streamError = RemoteLosslessStreamError.fileIOFailed("Opus stream exceeds maximum download limit.")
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
            streamError = RemoteLosslessStreamError.fileIOFailed("Opus stream exceeded maximum download limit.")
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
                if n == 0 { break }
                totalWritten += n
            }
        }

        var taskToCancel: URLSessionDataTask?
        condition.lock()
        if totalWritten == data.count {
            receivedBytes += Int64(totalWritten)
        } else if !isCancelled {
            streamError = RemoteLosslessStreamError.fileIOFailed("Short write to Opus cache.")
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
            streamError = RemoteLosslessStreamError.fileIOFailed("Truncated WebM Opus download (\(receivedBytes)/\(expectedTotalBytes) bytes).")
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
        try? FileManager.default.removeItem(at: finalCacheURL)
        try? FileManager.default.moveItem(at: partFileURL, to: finalCacheURL)
        Self.evictCacheIfNeeded(in: cacheDirectory)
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

    static func extractContentLength(from url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init)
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
