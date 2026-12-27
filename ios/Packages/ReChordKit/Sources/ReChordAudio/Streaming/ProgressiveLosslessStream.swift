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
    static let logger = Logger(subsystem: "com.rechord.app", category: "LosslessStream")
    static let maxCacheBytes: Int64 = 250 * 1024 * 1024 // 250 MB bounded LRU cache
    internal static let defaultMaxDownloadBytes: Int64 = 300 * 1024 * 1024 // 300 MB hard per-track cap
    static let stalePartFileAgeSeconds: TimeInterval = 3600 // 1 hour orphan sweep threshold
    static let prepareQueue = DispatchQueue(
        label: "com.rechord.lossless.prepare",
        qos: .userInitiated,
        attributes: .concurrent
    )
    static var defaultUserAgent: String { ReChordVersion.userAgent }

    public let sourceURL: URL
    public let headers: [String: String]
    public let hintedCodecName: String
    public let fileTypeHint: AudioFileTypeID
    let maxDownloadBytes: Int64
    let customSessionConfiguration: URLSessionConfiguration?

    let condition = NSCondition()
    var session: URLSession?
    var dataTask: URLSessionDataTask?
    let delegateQueue: OperationQueue

    let cacheDirectory: URL
    let finalCacheURL: URL
    let partFileURL: URL

    var writeFd: Int32 = -1
    var readFd: Int32 = -1

    var receivedBytes: Int64 = 0
    var expectedTotalBytes: Int64 = -1
    var responseContentType: String?
    var httpStatusCode: Int?
    var isFinished: Bool = false
    var isCancelled: Bool = false
    var isDownloadSuspended: Bool = false
    var headerVerified: Bool = false
    var streamError: Error?
    var didMoveToFinalCache: Bool = false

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

    func beginStreamOrCacheHit() throws -> Bool {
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

        // When hardware forces resampling (e.g. 44.1/96 kHz source on a fixed-48 kHz built-in speaker),
        // configure CoreAudio's internal AudioConverter for maximum mastering-grade SRC quality.
        if abs(sourceRate - targetSampleRate) > 0.5 {
            var converter: AudioConverterRef?
            var converterSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
            if ExtAudioFileGetProperty(extAudioFile, kExtAudioFileProperty_AudioConverter, &converterSize, &converter) == noErr,
               let converter {
                var quality: UInt32 = kAudioConverterQuality_Max
                AudioConverterSetProperty(
                    converter,
                    kAudioConverterSampleRateConverterQuality,
                    UInt32(MemoryLayout<UInt32>.size),
                    &quality
                )
                var complexity: UInt32 = kAudioConverterSampleRateConverterComplexity_Mastering
                AudioConverterSetProperty(
                    converter,
                    kAudioConverterSampleRateConverterComplexity,
                    UInt32(MemoryLayout<UInt32>.size),
                    &complexity
                )
                // Re-apply converter settings so ExtAudioFile adopts the updated SRC configuration.
                var converterConfig: CFArray? = nil
                ExtAudioFileSetProperty(
                    extAudioFile,
                    kExtAudioFileProperty_ConverterConfig,
                    UInt32(MemoryLayout<CFArray?>.size),
                    &converterConfig
                )
            }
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

}
