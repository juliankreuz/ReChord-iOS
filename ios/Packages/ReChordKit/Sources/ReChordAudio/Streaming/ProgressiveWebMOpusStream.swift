// Progressive disk-backed HTTP stream for WebM/Opus (YouTube itag 251).
import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

// MARK: - Progressive Disk-Backed WebM Opus HTTP Streamer

/// Progressive disk-backed HTTP stream for WebM/Opus (`audio/webm; codecs="opus"`, YouTube itag 251).
/// Downloads on a dedicated serial delegate queue, demuxes EBML Clusters + decodes Opus via CoreAudio
/// on a detached background task, and feeds planar Float32 stereo PCM into the lock-free SPSC ring buffer.
public final class ProgressiveWebMOpusStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let logger = Logger(subsystem: "com.rechord.app", category: "WebMOpusStream")
    static let maxCacheBytes: Int64 = 150 * 1024 * 1024 // 150 MB bounded LRU cache
    internal static let defaultMaxDownloadBytes: Int64 = 150 * 1024 * 1024 // 150 MB hard per-track cap
    static let stalePartFileAgeSeconds: TimeInterval = 3600 // 1 hour orphan sweep threshold
    static let prepareQueue = DispatchQueue(
        label: "com.rechord.webmopus.prepare",
        qos: .userInitiated,
        attributes: .concurrent
    )
    static var defaultUserAgent: String { ReChordVersion.userAgent }

    public let sourceURL: URL
    public let headers: [String: String]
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
    var httpStatusCode: Int?
    var isFinished: Bool = false
    var isCancelled: Bool = false
    var isDownloadSuspended: Bool = false
    var headerVerified: Bool = false
    var streamError: Error?
    var didMoveToFinalCache: Bool = false
    var parsedHeader: WebMOpusHeaderInfo?

    public convenience init(url: URL, headers: [String: String] = [:]) {
        self.init(
            url: url,
            headers: headers,
            cacheDirectory: nil,
            maxDownloadBytes: Self.defaultMaxDownloadBytes,
            sessionConfiguration: nil
        )
    }

    internal init(
        url: URL,
        headers: [String: String] = [:],
        cacheDirectory: URL? = nil,
        maxDownloadBytes: Int64 = ProgressiveWebMOpusStream.defaultMaxDownloadBytes,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.sourceURL = url
        self.headers = headers
        self.maxDownloadBytes = max(1024, maxDownloadBytes)
        self.customSessionConfiguration = sessionConfiguration

        let queue = OperationQueue()
        queue.name = "com.rechord.webmopus.net"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue

        let dir: URL
        if let cacheDirectory {
            dir = cacheDirectory
        } else {
            let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = cachesRoot.appendingPathComponent("ReChordOpusCache", isDirectory: true)
        }
        self.cacheDirectory = dir

        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        self.finalCacheURL = dir.appendingPathComponent("\(hash).webm")
        self.partFileURL = dir.appendingPathComponent("\(hash)-\(UUID().uuidString).webm.part")

        super.init()
    }

    deinit {
        cancel()
        closeFileDescriptors()
    }

    /// Returns true for WebM/Matroska Opus streams that require our EBML demuxer + CoreAudio Opus decoder.
    /// MP4-packaged Opus (`audio/mp4; codecs="opus"`, itag 774) plays natively via `AVPlayer` on iOS 18+.
    public static func shouldUseWebMOpusStreamer(codecName: String, mimeType: String?, url: URL) -> Bool {
        let lowerMime = (mimeType ?? "").lowercased()
        let lowerCodec = codecName.lowercased()
        let ext = url.pathExtension.lowercased()
        if ext == "webm" {
            return true
        }
        if lowerMime.contains("audio/mp4") || lowerMime.contains("mp4a") {
            return false
        }
        if lowerMime.contains("webm") && (lowerMime.contains("opus") || lowerCodec.contains("opus")) {
            return true
        }
        if lowerCodec == "opus" {
            if ext == "m4a" || ext == "mp4" || ext == "caf" {
                return false
            }
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let mimeParam = comps.queryItems?.first(where: { $0.name == "mime" })?.value?.lowercased(),
               mimeParam.contains("mp4") {
                return false
            }
            return true
        }
        return false
    }

    public func prepare(minBufferBytes: Int64 = 65_536, timeoutSeconds: Double = 10.0) async throws -> PreparedLosslessStreamInfo {
        let isCacheHit = try beginStreamOrCacheHit()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.prepareQueue.async {
                    do {
                        if !isCacheHit {
                            try self.waitForInitialBuffer(minBytes: minBufferBytes, timeoutSeconds: timeoutSeconds)
                        }
                        let info = try self.probeWebMHeader()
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

    /// Suspends the underlying progressive HTTP download while playback is paused.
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

    /// Wakes any blocked reader waiting on progressive download bytes (e.g. on decode task cancellation).
    public func wakeReaders() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    func beginStreamOrCacheHit() throws -> Bool {
        if sourceURL.isFileURL {
            let path = sourceURL.path
            guard FileManager.default.fileExists(atPath: path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let fileSize = attrs[.size] as? Int64,
                  fileSize > 1024 else {
                throw RemoteLosslessStreamError.fileIOFailed("Cached WebM Opus file unavailable.")
            }
            let fd = open(path, O_RDONLY)
            guard fd >= 0 else {
                throw RemoteLosslessStreamError.fileIOFailed("open local WebM failed errno=\(errno)")
            }
            condition.lock()
            self.readFd = fd
            self.receivedBytes = fileSize
            self.expectedTotalBytes = fileSize
            self.isFinished = true
            // Mark final so cancel()/deinit never deletes an externally managed cache file.
            self.didMoveToFinalCache = true
            condition.unlock()
            return true
        }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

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
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: finalCacheURL.path)
                return true
            }
        }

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
        if let clen = Self.extractContentLength(from: sourceURL), clen > 0 {
            self.expectedTotalBytes = clen
        }
        condition.unlock()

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

    /// Runs the progressive EBML demux + CoreAudio Opus decode loop on a dedicated non-cooperative decode queue,
    /// pushing planar Float32 stereo PCM into `renderState.ring`.
    /// Only calls `renderState.markEOF` on clean normal EOF (never on cancel, generation change, or errors).
    func decodeLoop(
        startSeconds: Double,
        targetSampleRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken = DecodeCancellationToken(),
        onDurationUpdated: (@Sendable (Double) -> Void)? = nil,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let isAborted: () -> Bool = {
            cancellationToken.isCancelled || renderState.currentGeneration() != generation
        }

        condition.lock()
        let header = parsedHeader
        condition.unlock()

        guard let header else {
            if !isAborted() && !checkCancelled() {
                onError?(currentStreamError()?.localizedDescription ?? "WebM Opus header unavailable.")
            }
            return
        }
        if let dur = header.durationSeconds, dur > 0 {
            onDurationUpdated?(dur)
        }

        let decoder: CoreAudioOpusDecoder
        do {
            decoder = try CoreAudioOpusDecoder(
                inputChannels: header.channelCount,
                outputSampleRate: targetSampleRate,
                outputGainLinear: header.outputGainLinear
            )
        } catch {
            Self.logger.error("CoreAudio Opus decoder init failed: \(error.localizedDescription, privacy: .public)")
            if !isAborted() && !checkCancelled() {
                onError?("CoreAudio Opus decoder init failed: \(error.localizedDescription)")
            }
            return
        }

        let targetMs = ReChordSafeMath.clampedFinite(startSeconds * 1000.0, min: 0, max: 86_400_000.0 * 7, default: 0)
        // Opus pre-roll on seek: start decoding ~80 ms earlier so decoder state converges cleanly
        let decodeFromMs = targetMs > 0.5 ? max(0, targetMs - 80.0) : 0.0
        var remainingPreSkipFrames: Int = targetMs < 0.5
            ? ReChordSafeMath.safeRoundedInt(Double(header.preSkipSamples48k) * (targetSampleRate / 48_000.0), min: 0, max: 1_000_000, default: 0)
            : 0

        var filePos = max(0, header.firstClusterOffset)
        var leftBuf = [Float](repeating: 0, count: 4096)
        var rightBuf = [Float](repeating: 0, count: 4096)
        var skipProcessor = SkipSilenceProcessor()
        let scaleMs = Double(header.timestampScaleNs) / 1_000_000.0
        let maxBlockPayloadBytes: UInt64 = 4 * 1024 * 1024

        var reachedNormalEOF = false

        while !isAborted() && !checkCancelled() {
            guard let (elemId, elemSizeOpt, payloadOffset) = readElementHeader(at: filePos, shouldCancel: isAborted) else {
                if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                    reachedNormalEOF = true
                }
                break
            }

            if elemId != WebMOpusDemuxer.idCluster {
                guard let elemSize = elemSizeOpt,
                      let elemSize64 = Int64(exactly: elemSize) else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    break
                }
                let (nextPos, ov) = payloadOffset.addingReportingOverflow(elemSize64)
                guard !ov, nextPos > filePos else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    break
                }
                filePos = nextPos
                continue
            }

            let clusterEnd: Int64?
            if let elemSize = elemSizeOpt {
                guard let elemSize64 = Int64(exactly: elemSize) else { break }
                let (endPos, ov) = payloadOffset.addingReportingOverflow(elemSize64)
                guard !ov, endPos >= payloadOffset else { break }
                clusterEnd = endPos
            } else {
                clusterEnd = nil
            }
            var clusterPos = payloadOffset
            var clusterTimestampMs: Double = 0

            while !isAborted() && !checkCancelled() {
                if let end = clusterEnd, clusterPos >= end {
                    break
                }
                guard let (childId, childSizeOpt, childPayloadOffset) = readElementHeader(at: clusterPos, shouldCancel: isAborted) else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    filePos = Int64.max
                    break
                }
                // Handle unknown-size Cluster terminating at the next top-level element (e.g. next Cluster or Cues)
                if clusterEnd == nil && (childId == WebMOpusDemuxer.idCluster || childId == 0x1C53BB6B || childId == WebMOpusDemuxer.idSegment) {
                    filePos = clusterPos
                    break
                }
                guard let childSize = childSizeOpt,
                      let childSize64 = Int64(exactly: childSize) else {
                    filePos = Int64.max
                    break
                }
                let (childNextPos, childOv) = childPayloadOffset.addingReportingOverflow(childSize64)
                guard !childOv, childNextPos >= childPayloadOffset else {
                    filePos = Int64.max
                    break
                }

                if childId == WebMOpusDemuxer.idClusterTimestamp {
                    if childSize <= 8,
                       let tsBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        let rawTs = WebMOpusDemuxer.readUIntBE(tsBytes, at: 0, length: tsBytes.count)
                        let tsMs = Double(rawTs) * scaleMs
                        if tsMs.isFinite {
                            clusterTimestampMs = tsMs
                        }
                    }
                } else if childId == WebMOpusDemuxer.idSimpleBlock {
                    if childSize <= maxBlockPayloadBytes,
                       let blockBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        processBlock(
                            payload: blockBytes,
                            header: header,
                            clusterTimestampMs: clusterTimestampMs,
                            decodeFromMs: decodeFromMs,
                            targetMs: targetMs,
                            targetSampleRate: targetSampleRate,
                            decoder: decoder,
                            remainingPreSkipFrames: &remainingPreSkipFrames,
                            leftBuf: &leftBuf,
                            rightBuf: &rightBuf,
                            skipProcessor: &skipProcessor,
                            generation: generation,
                            renderState: renderState,
                            cancellationToken: cancellationToken
                        )
                    }
                } else if childId == WebMOpusDemuxer.idBlockGroup {
                    if childSize <= maxBlockPayloadBytes,
                       let groupBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        var gPos = 0
                        while gPos < groupBytes.count {
                            guard let (gid, gidLen) = WebMOpusDemuxer.readElementID(from: groupBytes, at: gPos),
                                  let (gSizeOpt, gSizeLen) = WebMOpusDemuxer.readVINTSize(from: groupBytes, at: gPos + gidLen),
                                  let gSize = gSizeOpt else {
                                break
                            }
                            let gStart = gPos + gidLen + gSizeLen
                            guard gSize <= UInt64(max(0, groupBytes.count - gStart)) else { break }
                            let gEnd = gStart + Int(gSize)
                            guard gEnd <= groupBytes.count else { break }
                            if gid == WebMOpusDemuxer.idBlock {
                                processBlock(
                                    payload: Array(groupBytes[gStart..<gEnd]),
                                    header: header,
                                    clusterTimestampMs: clusterTimestampMs,
                                    decodeFromMs: decodeFromMs,
                                    targetMs: targetMs,
                                    targetSampleRate: targetSampleRate,
                                    decoder: decoder,
                                    remainingPreSkipFrames: &remainingPreSkipFrames,
                                    leftBuf: &leftBuf,
                                    rightBuf: &rightBuf,
                                    skipProcessor: &skipProcessor,
                                    generation: generation,
                                    renderState: renderState,
                                    cancellationToken: cancellationToken
                                )
                            }
                            gPos = gEnd
                        }
                    }
                }

                clusterPos = childNextPos
            }

            if filePos == Int64.max {
                break
            }
            if let end = clusterEnd {
                filePos = end
            } else if clusterPos > filePos {
                filePos = clusterPos
            }
        }

        if let err = currentStreamError() {
            if !isAborted() && !checkCancelled() {
                onError?(err.localizedDescription)
            }
            return
        }

        if reachedNormalEOF && !isAborted() && !checkCancelled() {
            renderState.markEOF(generation: generation)
        }
    }

    func processBlock(
        payload: [UInt8],
        header: WebMOpusHeaderInfo,
        clusterTimestampMs: Double,
        decodeFromMs: Double,
        targetMs: Double,
        targetSampleRate: Double,
        decoder: CoreAudioOpusDecoder,
        remainingPreSkipFrames: inout Int,
        leftBuf: inout [Float],
        rightBuf: inout [Float],
        skipProcessor: inout SkipSilenceProcessor,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken
    ) {
        let packets = WebMOpusDemuxer.parseBlockPackets(
            payload: payload,
            expectedTrack: header.audioTrackNumber,
            clusterTimestampMs: clusterTimestampMs,
            timestampScaleNs: header.timestampScaleNs
        )
        for pkt in packets {
            if cancellationToken.isCancelled || renderState.currentGeneration() != generation || checkCancelled() {
                return
            }
            // Skip packets strictly before our seek pre-roll window
            if pkt.timestampMs + Double(pkt.frameCount48k) / 48.0 < decodeFromMs {
                continue
            }

            let decodedFrames = decoder.decodePacket(
                pkt.data,
                frameCount48k: pkt.frameCount48k,
                leftOut: &leftBuf,
                rightOut: &rightBuf
            )
            guard decodedFrames > 0 else { continue }

            // Drop pre-roll packets before target seek timestamp
            if targetMs > 0.5 && pkt.timestampMs + Double(pkt.frameCount48k) / 48.0 <= targetMs {
                continue
            }

            var startOffset = 0
            if remainingPreSkipFrames > 0 {
                let drop = min(remainingPreSkipFrames, decodedFrames)
                remainingPreSkipFrames -= drop
                startOffset = drop
            }
            let rawFramesToWrite = decodedFrames - startOffset
            guard rawFramesToWrite > 0 else { continue }

            var skipResult = SkipSilenceChunkResult(emittedFrames: rawFramesToWrite, skippedFrames: 0)
            leftBuf.withUnsafeMutableBufferPointer { lPtr in
                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                    guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else { return }
                    skipResult = skipProcessor.processInPlace(
                        left: lBase.advanced(by: startOffset),
                        right: rBase.advanced(by: startOffset),
                        frameCount: rawFramesToWrite,
                        sampleRate: targetSampleRate,
                        enabled: renderState.isSkipSilenceEnabled
                    )
                }
            }
            let framesToWrite = skipResult.emittedFrames

            if framesToWrite > 0 {
                // Backpressure on SPSC ring buffer (capped threshold prevents deadlock if framesToWrite > ring capacity).
                let waitThreshold = min(framesToWrite, 4096)
                while renderState.ring.availableWriteFrames < waitThreshold {
                    if cancellationToken.isCancelled || renderState.currentGeneration() != generation || checkCancelled() {
                        return
                    }
                    let sleepSec = AudioTrackDecoder.idleSleepInterval(
                        isPlaying: renderState.isPlaying,
                        bufferedFrames: renderState.ring.availableReadFrames,
                        sampleRate: targetSampleRate
                    )
                    Thread.sleep(forTimeInterval: sleepSec)
                }

                var written = 0
                leftBuf.withUnsafeBufferPointer { lPtr in
                    rightBuf.withUnsafeBufferPointer { rPtr in
                        guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else { return }
                        while written < framesToWrite && !cancellationToken.isCancelled && renderState.currentGeneration() == generation && !checkCancelled() {
                            let n = renderState.ring.writePlanar(
                                left: lBase.advanced(by: startOffset + written),
                                right: rBase.advanced(by: startOffset + written),
                                frameCount: framesToWrite - written
                            )
                            if n > 0 {
                                renderState.skipTimeline.recordProduced(frames: n, generation: generation)
                                written += n
                            }
                            if written < framesToWrite {
                                Thread.sleep(forTimeInterval: renderState.isPlaying ? 0.01 : 0.12)
                            }
                        }
                    }
                }
            }
            if skipResult.skippedFrames > 0 && !cancellationToken.isCancelled && renderState.currentGeneration() == generation && !checkCancelled() {
                renderState.skipTimeline.recordSkipped(frames: skipResult.skippedFrames, generation: generation)
            }
        }
    }

}
