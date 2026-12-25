import AVFAudio
import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import ReChordAudio
@testable import ReChordCore
@testable import ReChordDSP

private final class Wave3MockURLProtocol: URLProtocol {
    private struct WeakBox: @unchecked Sendable {
        weak var value: URLProtocol?
    }

    typealias Handler = @Sendable (URLRequest) -> (HTTPURLResponse, Data, Error?)
    private static let handlers = Mutex<[String: Handler]>([:])

    static func register(token: String, handler: @escaping Handler) {
        handlers.withLock { $0[token] = handler }
    }

    static func unregister(token: String) {
        handlers.withLock { _ = $0.removeValue(forKey: token) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Wave3-Token") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let req = request
        let token = req.value(forHTTPHeaderField: "X-Wave3-Token") ?? ""
        let handler = Self.handlers.withLock { $0[token] }
        let box = WeakBox(value: self)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let proto = box.value else { return }
            guard let handler else {
                proto.client?.urlProtocol(proto, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            let (resp, body, err) = handler(req)
            proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                proto.client?.urlProtocol(proto, didLoad: body)
            }
            if let err {
                proto.client?.urlProtocol(proto, didFailWithError: err)
            } else {
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }
    }

    override func stopLoading() {}
}

@Suite("Wave 3 Audio Lifecycle & Hardening Tests")
struct Wave3AudioLifecycleTests {

    private func makeTestWAV(sampleRate: Double = 44_100, frameCount: Int = 8_192) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-wave3-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sine.wav")
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        )!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount))!
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let left = buffer.floatChannelData![0]
        let right = buffer.floatChannelData![1]
        for i in 0..<frameCount {
            let v = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / sampleRate)) * 0.25
            left[i] = v
            right[i] = v
        }
        try file.write(from: buffer)
        return url
    }

    // MARK: - H15: >4x Upsampling Capacity & Normal EOF Tail

    @Test("AudioTrackDecoder requiredOutputFrameCapacity scales dynamically for >4x upsampling (44.1 -> 384 kHz)")
    func upsamplingCapacityScalesDynamically() {
        let cap384 = AudioTrackDecoder.requiredOutputFrameCapacity(
            inputFrames: 4096,
            sourceSampleRate: 44_100,
            targetSampleRate: 384_000
        )
        // 4096 * (384000 / 44100) ≈ 35,667 + 1024 margin > 36,690 (well above old 16,384 cap)
        #expect(cap384 >= 36_690)

        let capSame = AudioTrackDecoder.requiredOutputFrameCapacity(
            inputFrames: 4096,
            sourceSampleRate: 48_000,
            targetSampleRate: 48_000
        )
        #expect(capSame >= 16_384)
    }

    @Test("AudioTrackDecoder upsamples 44.1 kHz -> 192 kHz cleanly without truncating and marks normal EOF")
    func localDecodeUpsampleReachesNormalEOF() throws {
        let wavURL = try makeTestWAV(sampleRate: 44_100, frameCount: 4_410)
        defer { try? FileManager.default.removeItem(at: wavURL.deletingLastPathComponent()) }

        let renderState = PlaybackRenderState(sampleRate: 192_000)
        let gen = renderState.configureTrack(sampleRate: 192_000, startFrame: 0, totalFrames: 19_200)
        let errorBox = Mutex<String?>(nil)

        AudioTrackDecoder.decodeLoop(
            url: wavURL,
            startFrame: 0,
            endFrame: 4_410,
            targetSampleRate: 192_000,
            generation: gen,
            renderState: renderState,
            cancellationToken: DecodeCancellationToken(),
            onError: { msg in errorBox.withLock { $0 = msg } }
        )

        #expect(errorBox.withLock { $0 } == nil)
        // 4,410 frames at 44.1 kHz = 0.1 s → ~19,200 frames at 192 kHz (must exceed old 16,384 truncation cap).
        let produced = renderState.ring.availableReadFrames
        #expect(produced >= 18_500)

        // Drain the ring buffer and confirm normal EOF triggers reachedEnd.
        renderState.setPlaying(true)
        var left = [Float](repeating: 0, count: 4096)
        var right = [Float](repeating: 0, count: 4096)
        for _ in 0..<10 {
            left.withUnsafeMutableBufferPointer { lPtr in
                right.withUnsafeMutableBufferPointer { rPtr in
                    renderState.render(
                        frameCount: 4096,
                        leftOut: lPtr.baseAddress!,
                        rightOut: rPtr.baseAddress!,
                        sampleRate: 192_000
                    )
                }
            }
        }
        #expect(renderState.playbackSnapshot().reachedEnd == true)
    }

    // MARK: - H8 & H9: Cancellation & Errors Never Mark Normal EOF

    @Test("AudioTrackDecoder does NOT markEOF on cancellation")
    func cancelledDecodeDoesNotMarkEOF() throws {
        let wavURL = try makeTestWAV(sampleRate: 48_000, frameCount: 4_800)
        defer { try? FileManager.default.removeItem(at: wavURL.deletingLastPathComponent()) }

        let renderState = PlaybackRenderState(sampleRate: 48_000)
        let gen = renderState.configureTrack(sampleRate: 48_000, startFrame: 0, totalFrames: 4_800)
        let token = DecodeCancellationToken()
        token.cancel()
        let errorBox = Mutex<String?>(nil)

        AudioTrackDecoder.decodeLoop(
            url: wavURL,
            startFrame: 0,
            endFrame: 4_800,
            targetSampleRate: 48_000,
            generation: gen,
            renderState: renderState,
            cancellationToken: token,
            onError: { msg in errorBox.withLock { $0 = msg } }
        )

        #expect(errorBox.withLock { $0 } == nil)
        renderState.setPlaying(true)
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        left.withUnsafeMutableBufferPointer { lPtr in
            right.withUnsafeMutableBufferPointer { rPtr in
                renderState.render(frameCount: 512, leftOut: lPtr.baseAddress!, rightOut: rPtr.baseAddress!)
            }
        }
        #expect(renderState.playbackSnapshot().reachedEnd == false)
    }

    @Test("AudioTrackDecoder reports onError on missing file and does NOT markEOF")
    func decodeErrorDoesNotMarkEOF() {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).flac")
        let renderState = PlaybackRenderState(sampleRate: 48_000)
        let gen = renderState.configureTrack(sampleRate: 48_000, startFrame: 0, totalFrames: 4_800)
        let errorBox = Mutex<String?>(nil)

        AudioTrackDecoder.decodeLoop(
            url: missingURL,
            startFrame: 0,
            endFrame: 4_800,
            targetSampleRate: 48_000,
            generation: gen,
            renderState: renderState,
            cancellationToken: DecodeCancellationToken(),
            onError: { msg in errorBox.withLock { $0 = msg } }
        )

        #expect(errorBox.withLock { $0 } != nil)
        renderState.setPlaying(true)
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        left.withUnsafeMutableBufferPointer { lPtr in
            right.withUnsafeMutableBufferPointer { rPtr in
                renderState.render(frameCount: 512, leftOut: lPtr.baseAddress!, rightOut: rPtr.baseAddress!)
            }
        }
        #expect(renderState.playbackSnapshot().reachedEnd == false)
    }

    // MARK: - H10 & M11: ProgressiveLosslessStream Cap, Truncation & Cache Integrity

    @Test("ProgressiveLosslessStream rejects oversized Content-Length and never leaves cache or .part files")
    func progressiveLosslessRejectsOversizedDownload() async throws {
        let token = "wave3-oversized-\(UUID().uuidString)"
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-wave3-cache-\(UUID().uuidString)", isDirectory: true)
        defer {
            Wave3MockURLProtocol.unregister(token: token)
            try? FileManager.default.removeItem(at: cacheDir)
        }

        let url = URL(string: "https://example.invalid/huge.wav")!
        Wave3MockURLProtocol.register(token: token) { _ in
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "99999999", "Content-Type": "audio/wav"]
            )!
            return (resp, Data(repeating: 0x55, count: 4096), nil)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wave3MockURLProtocol.self]
        let stream = ProgressiveLosslessStream(
            url: url,
            headers: ["X-Wave3-Token": token],
            codecName: "WAV",
            cacheDirectory: cacheDir,
            maxDownloadBytes: 2048,
            sessionConfiguration: config
        )

        var caughtError: Error?
        do {
            _ = try await stream.prepare(minBufferBytes: 512, timeoutSeconds: 2.0)
        } catch {
            caughtError = error
        }
        #expect(caughtError != nil)
        stream.cancel()

        // Allow URLSession delegate cleanup briefly.
        try? await Task.sleep(for: .milliseconds(50))
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path)) ?? []
        #expect(entries.isEmpty)
    }

    @Test("ProgressiveLosslessStream refuses to promote truncated download to final cache")
    func progressiveLosslessRejectsTruncatedCachePromotion() async throws {
        let token = "wave3-truncated-\(UUID().uuidString)"
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-wave3-trunc-\(UUID().uuidString)", isDirectory: true)
        defer {
            Wave3MockURLProtocol.unregister(token: token)
            try? FileManager.default.removeItem(at: cacheDir)
        }

        let wavURL = try makeTestWAV(sampleRate: 44_100, frameCount: 2_048)
        defer { try? FileManager.default.removeItem(at: wavURL.deletingLastPathComponent()) }
        let wavData = try Data(contentsOf: wavURL)
        let claimedLength = wavData.count + 50_000 // Server claims more bytes than it sends

        let url = URL(string: "https://example.invalid/truncated.wav")!
        Wave3MockURLProtocol.register(token: token) { _ in
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(claimedLength)", "Content-Type": "audio/wav"]
            )!
            return (resp, wavData, nil)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wave3MockURLProtocol.self]
        let stream = ProgressiveLosslessStream(
            url: url,
            headers: ["X-Wave3-Token": token],
            codecName: "WAV",
            cacheDirectory: cacheDir,
            sessionConfiguration: config
        )

        var caughtError: Error?
        do {
            _ = try await stream.prepare(minBufferBytes: 1024, timeoutSeconds: 2.0)
        } catch {
            caughtError = error
        }
        // Either prepare fails on truncated streamError or never promotes to final cache.
        try? await Task.sleep(for: .milliseconds(80))
        stream.cancel()
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path)) ?? []
        let promotedFiles = entries.filter { !$0.hasSuffix(".part") }
        #expect(promotedFiles.isEmpty)
        _ = caughtError
    }

    // MARK: - H13: Audio Session Interruption & Media Services Reset

    @Test("Interruption ended with shouldResume does NOT start playback if paused before interruption")
    @MainActor
    func interruptionDoesNotResumeWhenAlreadyPaused() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "wave3-int-\(UUID().uuidString)")!)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
        let song = Song(videoId: "local::t1", title: "Track", artist: "Artist", sourceKind: .local)
        engine.playCollection([song], startIndex: 0)
        engine.pause()

        #expect(engine.isPlaying == false)
        #expect(engine.wantsPlayback == false)

        engine.handleAudioSessionEvent(.interruptionBegan)
        engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))

        #expect(engine.isPlaying == false)
        #expect(engine.wantsPlayback == false)
    }

    @Test("mediaServicesReset pauses playback and marks audio hardware suspended")
    @MainActor
    func mediaServicesResetResetsEngineState() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "wave3-msr-\(UUID().uuidString)")!)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)

        engine.handleAudioSessionEvent(.mediaServicesReset)

        #expect(engine.isPlaying == false)
        #expect(engine.wantsPlayback == false)
        #expect(engine.isAudioHardwareSuspendedForIdle == true)
    }

    // MARK: - H14: RemoteStreamPlayer Generation-Guarded Observers

    @Test("RemoteStreamPlayer ignores stale end/fail notifications after stop()")
    @MainActor
    func remoteStreamPlayerIgnoresStaleNotifications() async {
        let player = RemoteStreamPlayer()
        var endCount = 0
        var errCount = 0
        player.onTrackEnded = { endCount += 1 }
        player.onPlaybackError = { _ in errCount += 1 }

        let source = RemoteAudioSource(url: URL(string: "https://example.invalid/a.m4a")!, codecName: "AAC")
        player.load(source: source, autoPlay: false)
        let staleItem = player.audioPlayer?.currentItem
        #expect(staleItem != nil)

        // Post notifications and immediately stop before the main-actor Task delivers them.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: staleItem)
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: staleItem)
        player.stop()

        try? await Task.sleep(for: .milliseconds(40))
        #expect(endCount == 0)
        #expect(errCount == 0)
    }

    // MARK: - L8: WebMOpusDemuxer Negative Offset Guards

    @Test("WebMOpusDemuxer safely handles negative offsets without trapping")
    func webmDemuxerNegativeOffsetGuards() {
        let sample: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3, 0x81, 0x42, 0x86, 0x81]
        #expect(WebMOpusDemuxer.readElementID(from: sample, at: -1) == nil)
        #expect(WebMOpusDemuxer.readVINTSize(from: sample, at: -1) == nil)
        #expect(WebMOpusDemuxer.readSignedVINT(from: sample, at: -1) == nil)
        #expect(WebMOpusDemuxer.readUIntBE(sample, at: -1, length: 4) == 0)
        #expect(WebMOpusDemuxer.readFloatBE(sample, at: -1, length: 4) == 0)
    }
}
