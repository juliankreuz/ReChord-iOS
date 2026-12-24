// ReChordAudio — Progressive CoreAudio lossless HTTP streamer + bounded LRU disk cache.
// Enables true bit-exact FLAC / ALAC / WAV / AIFF streaming from Open Add-ons and remote servers
// through AVAudioEngine + lock-free PlaybackRenderState (with full EQ, ReplayGain, Spectrum,
// and USB DAC native sample-rate switching) instead of AVPlayer (which rejects raw HTTP FLAC).
// Strictly keeps all locks, disk I/O, and network I/O off the real-time audio render callback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

/// Result of preparing a remote lossless stream for CoreAudio decoding.
public struct PreparedLosslessStreamInfo: Sendable, Equatable {
    public let codecName: String
    public let sampleRateHz: Int
    public let bitDepth: Int
    public let channelCount: Int
    public let durationSeconds: Double?
    public let isLossless: Bool
    public let isDolbyAtmos: Bool
    public let totalFileFrames: Int64?
}

public enum RemoteLosslessStreamError: Error, LocalizedError, Sendable {
    case httpStatus(Int)
    case nonAudioPayload(String)
    case cancelled
    case timeout
    case coreAudioOpenFailed(OSStatus)
    case coreAudioFormatFailed(OSStatus)
    case fileIOFailed(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "Remote lossless server returned HTTP \(code)."
        case .nonAudioPayload(let detail): return "Remote stream is not valid audio (\(detail))."
        case .cancelled: return "Stream cancelled."
        case .timeout: return "Timed out buffering remote lossless stream."
        case .coreAudioOpenFailed(let status): return "CoreAudio could not open lossless stream (OSStatus \(status))."
        case .coreAudioFormatFailed(let status): return "CoreAudio could not configure lossless decoder (OSStatus \(status))."
        case .fileIOFailed(let msg): return "Stream cache I/O failed: \(msg)."
        }
    }
}

/// Progressive disk-backed HTTP stream feeding Apple's native CoreAudio `AudioFile` + `ExtAudioFile` decoder.
/// Threading contract:
/// - Network writes happen on a dedicated serial `OperationQueue`.
/// - CoreAudio reads happen on a detached background decode `Task`.
/// - Real-time `AVAudioSourceNode` render thread NEVER touches this object (reads only from lock-free SPSC ring).
public final class ProgressiveLosslessStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.rechord.app", category: "LosslessStream")
    private static let maxCacheBytes: Int64 = 250 * 1024 * 1024 // 250 MB bounded LRU cache
    internal static let defaultMaxDownloadBytes: Int64 = 300 * 1024 * 1024 // 300 MB hard per-track cap
    private static let stalePartFileAgeSeconds: TimeInterval = 3600 // 1 hour orphan sweep threshold
    private static let prepareQueue = DispatchQueue(
        label: "com.rechord.lossless.prepare",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static var defaultUserAgent: String { ReChordVersion.userAgent }

    public let sourceURL: URL
    public let headers: [String: String]
    public let hintedCodecName: String
    public let fileTypeHint: AudioFileTypeID
    private let maxDownloadBytes: Int64
    private let customSessionConfiguration: URLSessionConfiguration?

    private let condition = NSCondition()
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private let delegateQueue: OperationQueue

    private let cacheDirectory: URL
    private let finalCacheURL: URL
    private let partFileURL: URL

    private var writeFd: Int32 = -1
    private var readFd: Int32 = -1

    private var receivedBytes: Int64 = 0
    private var expectedTotalBytes: Int64 = -1
    private var responseContentType: String?
    private var httpStatusCode: Int?
    private var isFinished: Bool = false
    private var isCancelled: Bool = false
    private var isDownloadSuspended: Bool = false
    private var headerVerified: Bool = false
    private var streamError: Error?
    private var didMoveToFinalCache: Bool = false

    public convenience init(url: URL, headers: [String: String] = [:], codecName: String) {
        self.init(
            url: url,
            headers: headers,
            codecName: codecName,
            cacheDirectory: nil,
            maxDownloadBytes: Self.defaultMaxDownloadBytes,
            sessionConfiguration: nil
        )
    }

    internal init(
        url: URL,
        headers: [String: String] = [:],
        codecName: String,
        cacheDirectory: URL? = nil,
        maxDownloadBytes: Int64 = ProgressiveLosslessStream.defaultMaxDownloadBytes,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.sourceURL = url
        self.headers = headers
        self.hintedCodecName = codecName
        self.fileTypeHint = Self.audioFileTypeHint(forCodec: codecName, url: url)
        self.maxDownloadBytes = max(1024, maxDownloadBytes)
        self.customSessionConfiguration = sessionConfiguration

        let queue = OperationQueue()
        queue.name = "com.rechord.lossless.net"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue

        let dir: URL
        if let cacheDirectory {
            dir = cacheDirectory
        } else {
            let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = cachesRoot.appendingPathComponent("ReChordStreamCache", isDirectory: true)
        }
        self.cacheDirectory = dir

        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let ext = Self.fileExtension(forCodec: codecName, url: url)
        self.finalCacheURL = dir.appendingPathComponent("\(hash).\(ext)")
        self.partFileURL = dir.appendingPathComponent("\(hash)-\(UUID().uuidString).\(ext).part")

        super.init()
    }

    deinit {
        cancel()
        closeFileDescriptors()
    }

    /// Starts streaming (or hits disk cache immediately) and waits on a dedicated non-cooperative GCD queue
    /// until enough header/audio bytes arrive to verify the true format via `StreamFormatProbe` and CoreAudio.
    public func prepare(minBufferBytes: Int64 = 98_304, timeoutSeconds: Double = 10.0) async throws -> PreparedLosslessStreamInfo {
        let isCacheHit = try beginStreamOrCacheHit()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.prepareQueue.async {
                    do {
                        if !isCacheHit {
                            try self.waitForInitialBuffer(minBytes: minBufferBytes, timeoutSeconds: timeoutSeconds)
                        }
                        let info = try self.probePreparedHeader()
                        continuation.resume(returning: info)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// Suspends the underlying progressive HTTP download while playback is paused to avoid background network/disk churn.
    public func suspendDownload() {
        condition.lock()
        let task = (!isCancelled && !isFinished && !isDownloadSuspended) ? dataTask : nil
        if task != nil {
            isDownloadSuspended = true
        }
        condition.unlock()
        task?.suspend()
    }

    /// Resumes a suspended progressive HTTP download when playback resumes or seeks.
    public func resumeDownload() {
        condition.lock()
        let task = (!isCancelled && !isFinished && isDownloadSuspended) ? dataTask : nil
        if task != nil {
            isDownloadSuspended = false
            condition.broadcast()
        }
        condition.unlock()
        task?.resume()
    }

    /// Wakes any CoreAudio reader thread blocked on `condition.wait` (e.g., when cancelling a stale decode on seek).
    public func wakeReaders() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    private func beginStreamOrCacheHit() throws -> Bool {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        // 1. Instant cache hit path if full file is already on disk
        if FileManager.default.fileExists(atPath: finalCacheURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: finalCacheURL.path),
           let fileSize = attrs[.size] as? Int64,
           fileSize > 1024 {
            let fd = open(finalCacheURL.path, O_RDONLY)
            if fd >= 0 {
                condition.lock()
                self.readFd = fd
                self.receivedBytes = fileSize
                self.expectedTotalBytes = fileSize
                self.isFinished = true
                self.didMoveToFinalCache = true
                condition.unlock()
                // Touch modification date for LRU ordering
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: finalCacheURL.path)
                return true
            }
        }

        // 2. Open temp .part file for progressive write + concurrent lock-free POSIX pread
        let wfd = open(partFileURL.path, O_CREAT | O_TRUNC | O_WRONLY, 0o644)
        guard wfd >= 0 else {
            throw RemoteLosslessStreamError.fileIOFailed("open write failed errno=\(errno)")
        }
        let rfd = open(partFileURL.path, O_RDONLY)
        guard rfd >= 0 else {
            close(wfd)
            try? FileManager.default.removeItem(at: partFileURL)
            throw RemoteLosslessStreamError.fileIOFailed("open read failed errno=\(errno)")
        }

        condition.lock()
        self.writeFd = wfd
        self.readFd = rfd
        condition.unlock()

        // 3. Kick off progressive HTTP download
        let config = customSessionConfiguration ?? {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 600
            return cfg
        }()
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)

        var request = URLRequest(url: sourceURL)
        request.httpMethod = "GET"
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }

        let task = urlSession.dataTask(with: request)
        condition.lock()
        self.session = urlSession
        self.dataTask = task
        condition.unlock()
        task.resume()
        return false
    }

    /// Cancels download and wakes any blocked CoreAudio reader immediately.
    public func cancel() {
        condition.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        let task = dataTask
        let sess = session
        dataTask = nil
        session = nil
        let shouldDeletePart = !didMoveToFinalCache
        condition.broadcast()
        condition.unlock()

        if !alreadyCancelled {
            task?.cancel()
            sess?.invalidateAndCancel()
            if shouldDeletePart {
                try? FileManager.default.removeItem(at: partFileURL)
            }
        }
    }

    /// Runs the CoreAudio progressive decode loop on a dedicated non-cooperative decode queue,
    /// pushing float32 stereo PCM into the lock-free SPSC ring buffer inside `PlaybackRenderState`.
    /// Calls `markEOF` strictly on normal EOF; propagates open/read/network failures via `onError`.
    func decodeLoop(
        startSeconds: Double,
        targetSampleRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken = DecodeCancellationToken(),
        onDurationUpdated: (@Sendable (Double) -> Void)? = nil,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let isStillActive: () -> Bool = {
            !cancellationToken.isCancelled && renderState.currentGeneration() == generation && !self.checkCancelled()
        }

        let readContext = CoreAudioReadContext(stream: self, shouldAbort: {
            cancellationToken.isCancelled || renderState.currentGeneration() != generation
        })
        let rawContext = Unmanaged.passRetained(readContext).toOpaque()
        defer { Unmanaged<CoreAudioReadContext>.fromOpaque(rawContext).release() }

        var audioFileID: AudioFileID?
        let openStatus = AudioFileOpenWithCallbacks(
            rawContext,
            Self.coreAudioReadProc,
            nil,
            Self.coreAudioGetSizeProc,
            nil,
            effectiveFileTypeHint(),
            &audioFileID
        )
        guard openStatus == noErr, let fileID = audioFileID else {
            Self.logger.error("AudioFileOpenWithCallbacks failed status=\(openStatus, privacy: .public) url=\(self.sourceURL.host ?? "", privacy: .public)")
            if isStillActive() {
                onError?(currentStreamError()?.localizedDescription ?? RemoteLosslessStreamError.coreAudioOpenFailed(openStatus).localizedDescription)
            }
            return
        }
        defer { AudioFileClose(fileID) }

        var extFile: ExtAudioFileRef?
        let wrapStatus = ExtAudioFileWrapAudioFileID(fileID, false, &extFile)
        guard wrapStatus == noErr, let extAudioFile = extFile else {
            Self.logger.error("ExtAudioFileWrapAudioFileID failed status=\(wrapStatus, privacy: .public)")
            if isStillActive() {
                onError?(RemoteLosslessStreamError.coreAudioFormatFailed(wrapStatus).localizedDescription)
            }
            return
        }
        defer { ExtAudioFileDispose(extAudioFile) }

        // Read source format + duration
        var fileASBD = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ExtAudioFileGetProperty(extAudioFile, kExtAudioFileProperty_FileDataFormat, &asbdSize, &fileASBD)

        var fileFrames: Int64 = 0
        var framesSize = UInt32(MemoryLayout<Int64>.size)
        ExtAudioFileGetProperty(extAudioFile, kExtAudioFileProperty_FileLengthFrames, &framesSize, &fileFrames)

        let sourceRate = (fileASBD.mSampleRate.isFinite && fileASBD.mSampleRate > 0) ? fileASBD.mSampleRate : targetSampleRate
        if fileFrames > 0 && sourceRate.isFinite && sourceRate > 0 {
            let measured = ReChordSafeMath.clampedFinite(Double(fileFrames) / sourceRate, min: 0, max: 86_400.0 * 7, default: 0)
            if measured > 0 {
                onDurationUpdated?(measured)
            }
        }

        // Configure client output: non-interleaved Float32 stereo at targetSampleRate
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: targetSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let clientSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let setStatus = ExtAudioFileSetProperty(extAudioFile, kExtAudioFileProperty_ClientDataFormat, clientSize, &clientASBD)
        guard setStatus == noErr else {
            Self.logger.error("ExtAudioFileSetProperty ClientDataFormat failed status=\(setStatus, privacy: .public)")
            if isStillActive() {
                onError?(RemoteLosslessStreamError.coreAudioFormatFailed(setStatus).localizedDescription)
            }
            return
        }

        if startSeconds.isFinite && startSeconds > 0.05 && sourceRate.isFinite && sourceRate > 0 {
            let upperFrame = fileFrames > 0 ? fileFrames : Int64.max
            let targetFrame = ReChordSafeMath.safeRoundedInt64(startSeconds * sourceRate, min: 0, max: upperFrame, default: 0)
            let seekStatus = ExtAudioFileSeek(extAudioFile, targetFrame)
            if seekStatus != noErr {
                Self.logger.warning("ExtAudioFileSeek(\(targetFrame)) returned status=\(seekStatus, privacy: .public)")
            }
        }

        let chunkFrames: UInt32 = 4096
        var leftBuf = [Float](repeating: 0, count: Int(chunkFrames))
        var rightBuf = [Float](repeating: 0, count: Int(chunkFrames))
        let ablPtr = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(ablPtr.unsafeMutablePointer) }

        var reachedNormalEOF = false
        var decodeErrorMessage: String? = nil
        var skipProcessor = SkipSilenceProcessor()

        while isStillActive() {
            if renderState.ring.availableWriteFrames < Int(chunkFrames * 2) {
                let sleepSec = AudioTrackDecoder.idleSleepInterval(
                    isPlaying: renderState.isPlaying,
                    bufferedFrames: renderState.ring.availableReadFrames,
                    sampleRate: targetSampleRate
                )
                Thread.sleep(forTimeInterval: sleepSec)
                continue
            }

            var ioFrames = chunkFrames
            let readStatus: OSStatus = leftBuf.withUnsafeMutableBufferPointer { lPtr in
                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                    ablPtr[0] = AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: chunkFrames * 4,
                        mData: lPtr.baseAddress
                    )
                    ablPtr[1] = AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: chunkFrames * 4,
                        mData: rPtr.baseAddress
                    )
                    return ExtAudioFileRead(extAudioFile, &ioFrames, ablPtr.unsafeMutablePointer)
                }
            }

            if readStatus != noErr {
                Self.logger.error("ExtAudioFileRead ended with status=\(readStatus, privacy: .public)")
                if isStillActive() {
                    decodeErrorMessage = currentStreamError()?.localizedDescription
                        ?? "Lossless stream decode failed (OSStatus \(readStatus))."
                }
                break
            }
            if ioFrames == 0 {
                if let err = currentStreamError() {
                    decodeErrorMessage = err.localizedDescription
                } else {
                    reachedNormalEOF = true
                }
                break
            }

            let rawTotal = Int(ioFrames)
            var result = SkipSilenceChunkResult(emittedFrames: rawTotal, skippedFrames: 0)
            leftBuf.withUnsafeMutableBufferPointer { lPtr in
                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                    guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else { return }
                    result = skipProcessor.processInPlace(
                        left: lBase,
                        right: rBase,
                        frameCount: rawTotal,
                        sampleRate: targetSampleRate,
                        enabled: renderState.isSkipSilenceEnabled
                    )
                    let total = result.emittedFrames
                    var written = 0
                    while written < total && isStillActive() {
                        let n = renderState.ring.writePlanar(
                            left: lBase.advanced(by: written),
                            right: rBase.advanced(by: written),
                            frameCount: total - written
                        )
                        if n > 0 {
                            renderState.skipTimeline.recordProduced(frames: n, generation: generation)
                            written += n
                        }
                        if written < total {
                            Thread.sleep(forTimeInterval: renderState.isPlaying ? 0.012 : 0.15)
                        }
                    }
                }
            }
            if result.skippedFrames > 0 && isStillActive() {
                renderState.skipTimeline.recordSkipped(frames: result.skippedFrames, generation: generation)
            }
        }

        if let errMsg = decodeErrorMessage {
            if isStillActive() {
                onError?(errMsg)
            }
            return
        }

        if reachedNormalEOF && isStillActive() && currentStreamError() == nil {
            renderState.markEOF(generation: generation)
        }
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

    private func promotePartFileToCache() {
        // Atomically promote finished .part file into bounded LRU cache; open readFd follows inode seamlessly.
        try? FileManager.default.removeItem(at: finalCacheURL)
        try? FileManager.default.moveItem(at: partFileURL, to: finalCacheURL)
        Self.evictCacheIfNeeded(in: cacheDirectory)
    }

    // MARK: - Internal Buffering & Probing

    private func waitForInitialBuffer(minBytes: Int64, timeoutSeconds: Double) throws {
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

    private func probePreparedHeader() throws -> PreparedLosslessStreamInfo {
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

        let sr = probed.sampleRateHz ?? (asbd.mSampleRate > 0 ? Int(asbd.mSampleRate.rounded()) : 44_100)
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

    private func effectiveFileTypeHint() -> AudioFileTypeID {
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

    private func checkCancelled() -> Bool {
        condition.lock()
        let c = isCancelled
        condition.unlock()
        return c
    }

    private func currentStreamError() -> Error? {
        condition.lock()
        let err = streamError
        condition.unlock()
        return err
    }

    private static func preadRetry(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int, offset: off_t) -> Int {
        while true {
            let n = pread(fd, buffer, count, offset)
            if n < 0 && errno == EINTR { continue }
            return n
        }
    }

    private func closeFileDescriptors() {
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

    private final class CoreAudioReadContext {
        let stream: ProgressiveLosslessStream
        let shouldAbort: () -> Bool

        init(stream: ProgressiveLosslessStream, shouldAbort: @escaping () -> Bool) {
            self.stream = stream
            self.shouldAbort = shouldAbort
        }
    }

    private static let coreAudioReadProc: AudioFile_ReadProc = { clientData, inPosition, requestCount, buffer, actualCount in
        let ctx = Unmanaged<CoreAudioReadContext>.fromOpaque(clientData).takeUnretainedValue()
        return ctx.stream.handleCoreAudioRead(
            position: inPosition,
            requestCount: requestCount,
            buffer: buffer,
            actualCount: actualCount,
            shouldAbort: ctx.shouldAbort
        )
    }

    private static let coreAudioGetSizeProc: AudioFile_GetSizeProc = { clientData in
        let ctx = Unmanaged<CoreAudioReadContext>.fromOpaque(clientData).takeUnretainedValue()
        return ctx.stream.handleCoreAudioGetSize()
    }

    private func handleCoreAudioRead(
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

    private func handleCoreAudioGetSize() -> Int64 {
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

    private static func audioFileTypeHint(forCodec codec: String, url: URL) -> AudioFileTypeID {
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

    private static func fileExtension(forCodec codec: String, url: URL) -> String {
        let lower = codec.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("alac") || lower.contains("aac") { return "m4a" }
        if lower.contains("wav") || lower.contains("pcm") { return "wav" }
        if lower.contains("aif") { return "aiff" }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? "flac" : ext
    }

    private static func evictCacheIfNeeded(in directory: URL) {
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
