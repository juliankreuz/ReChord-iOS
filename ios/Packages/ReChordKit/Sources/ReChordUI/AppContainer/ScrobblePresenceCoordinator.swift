// ReChordUI — Coordinates live ListenBrainz scrobbling & Discord Rich Presence with ReChordPlayerEngine.
// Aligned 1:1 with Android ScrobblePresence.kt (zero Combine, Swift 6 MainActor + Observation).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import OSLog
import ReChordAudio
import ReChordCore
import ReChordNetwork

/// Bridges playback lifecycle events and user settings into `ListenBrainzClient` and `DiscordGatewayClient`.
@MainActor
public final class ScrobblePresenceCoordinator {
    private static let logger = Logger(subsystem: "com.rechord.ios", category: "ScrobblePresence")
    private static let discordPushDebounceSeconds: Double = 0.35
    private static let bufferingClearDelaySeconds: Double = 3.0

    private let player: ReChordPlayerEngine
    private let settings: AppSettings

    // MARK: ListenBrainz session state
    private var listenBrainzSong: Song?
    private var listenBrainzStartDate: Date?
    private var listenBrainzDurationMs: Int64?
    private var listenBrainzLastPositionMs: Int64 = 0
    private var listenBrainzAccumulatedPlayedMs: Int64 = 0
    private var listenBrainzLastResumeDate: Date?
    private var listenBrainzSubmittedCurrent = false

    // MARK: Discord Gateway state
    private var discordGateway: DiscordGatewayClient?
    private var discordGatewayAuthKey: String?
    private var discordPresenceUp = false
    private var lastDiscordVideoId: String?
    private var lastDiscordDurationMs: Int64 = 0
    private var discordUpdateTask: Task<Void, Never>?
    private var discordClearTask: Task<Void, Never>?
    private var discordLifecycleTask: Task<Void, Never>?

    // MARK: Observation tracking
    private var isStarted = false
    private var lastObservedSongId: String?
    private var lastObservedIsPlaying = false
    private var lastObservedWantsPlayback = false
    private var lastObservedFormat: PlaybackAudioFormat = .empty
    private var lastObservedDiscordDisplayKey = ""
    private var lastObservedDiscordRpcEnabled = false
    private var lastObservedListenBrainzEnabled = false
    private var notificationObservers: [NSObjectProtocol] = []

    public init(player: ReChordPlayerEngine, settings: AppSettings) {
        self.player = player
        self.settings = settings
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lastObservedListenBrainzEnabled = settings.listenBrainzEnabled
        lastObservedDiscordRpcEnabled = settings.discordRpcEnabled
        lastObservedDiscordDisplayKey = currentDiscordDisplayKey()

        player.onSeekCompleted = { [weak self] _ in
            self?.handleSeekCompleted()
        }
        player.onNaturalTrackEnded = { [weak self] song, elapsedSeconds, durationSeconds in
            self?.handleNaturalTrackEnded(song: song, elapsedSeconds: elapsedSeconds, durationSeconds: durationSeconds)
        }

        let center = NotificationCenter.default
        notificationObservers.append(
            center.addObserver(forName: .rechordDiscordCredentialsDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleDiscordGatewaySync()
                }
            }
        )
        notificationObservers.append(
            center.addObserver(forName: .rechordListenBrainzTokenDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleListenBrainzActivated()
                }
            }
        )

        observePlaybackAndSettings()
        scheduleDiscordGatewaySync()
    }

    public func flushListenBrainzOnBootstrap() async {
        guard settings.listenBrainzEnabled else { return }
        let hasToken = await ListenBrainzClient.shared.hasSavedToken()
        guard hasToken else { return }
        _ = await ListenBrainzClient.shared.flushOutbox()
    }

    public func handleMemoryWarning() async {
        await DiscordArtworkLookup.shared.trimMemory()
    }

    public func close() {
        isStarted = false
        finalizeOpenListenIfEligible(ended: false, playedMsOverride: nil)
        resetListenBrainzTracking()
        player.onSeekCompleted = nil
        player.onNaturalTrackEnded = nil
        let center = NotificationCenter.default
        for observer in notificationObservers {
            center.removeObserver(observer)
        }
        notificationObservers.removeAll()
        discordLifecycleTask?.cancel()
        discordLifecycleTask = nil
        discordClearTask?.cancel()
        discordClearTask = nil
        discordUpdateTask?.cancel()
        discordUpdateTask = nil
        if let gateway = discordGateway {
            discordGateway = nil
            discordGatewayAuthKey = nil
            let wasUp = discordPresenceUp
            discordPresenceUp = false
            let status = settings.discordStatus
            Task.detached(priority: .utility) {
                await gateway.disconnect(clearFirst: wasUp, status: status)
            }
        }
    }

    // MARK: - Observation Loop (Zero Combine)

    private func observePlaybackAndSettings() {
        guard isStarted else { return }
        withObservationTracking {
            _ = player.queue.currentSong?.videoId
            _ = player.isPlaying
            _ = player.isBuffering
            _ = player.wantsPlayback
            _ = player.activeFormat
            _ = settings.listenBrainzEnabled
            _ = settings.scrobblePrimaryArtistOnly
            _ = settings.discordRpcEnabled
            _ = settings.discordStatus
            _ = settings.discordActivityKind
            _ = settings.discordActivityName
            _ = settings.discordArtworkSource
            _ = settings.discordUseDetails
            _ = settings.discordShowAudioQuality
            _ = settings.discordShowOutputDevice
            _ = settings.discordButton1Text
            _ = settings.discordButton1Visible
            _ = settings.discordButton2Text
            _ = settings.discordButton2Visible
            _ = settings.playbackSpeed
            _ = settings.appMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.reconcileObservedState()
                self.observePlaybackAndSettings()
            }
        }
    }

    private func reconcileObservedState() {
        let currentSong = player.currentSong
        let currentSongId = currentSong?.videoId
        let isPlaying = player.isPlaying
        let wantsPlayback = player.wantsPlayback
        let format = player.activeFormat

        // Track change detection
        let songChanged = (currentSongId != lastObservedSongId)
        if songChanged {
            if let prevSong = listenBrainzSong, prevSong.videoId != currentSongId {
                finalizeOpenListenIfEligible(ended: false, playedMsOverride: listenBrainzLastPositionMs)
                resetListenBrainzTracking()
            }
            lastObservedSongId = currentSongId
            if let song = currentSong, isPlaying {
                openListenBrainzSession(song: song, positionMs: currentPositionMs(), durationMs: currentDurationMs(for: song))
            }
        }

        // Play / pause transitions
        let playingChanged = (isPlaying != lastObservedIsPlaying) || (wantsPlayback != lastObservedWantsPlayback)
        if playingChanged {
            lastObservedIsPlaying = isPlaying
            lastObservedWantsPlayback = wantsPlayback
            handlePlayingStateChanged(song: currentSong, isPlaying: isPlaying, wantsPlayback: wantsPlayback)
        } else if songChanged {
            if isPlaying {
                pushDiscordPresence()
            } else if currentSong == nil {
                clearDiscordPresence()
            }
        }

        // Keep ListenBrainz observed position fresh on state events
        if isPlaying, let song = currentSong, listenBrainzSong?.videoId == song.videoId {
            let pos = currentPositionMs()
            if pos > listenBrainzLastPositionMs {
                listenBrainzLastPositionMs = pos
            }
            if listenBrainzDurationMs == nil, let dur = currentDurationMs(for: song) {
                listenBrainzDurationMs = dur
            }
            if lastDiscordVideoId == song.videoId, lastDiscordDurationMs <= 0, let dur = currentDurationMs(for: song), dur > 0 {
                pushDiscordPresence()
            }
        }

        // ListenBrainz master switch turned on mid-playback
        if settings.listenBrainzEnabled != lastObservedListenBrainzEnabled {
            lastObservedListenBrainzEnabled = settings.listenBrainzEnabled
            if settings.listenBrainzEnabled {
                handleListenBrainzActivated()
            }
        }

        // Discord master switch sync (only when master toggle flips, not on every playback tick)
        if settings.discordRpcEnabled != lastObservedDiscordRpcEnabled {
            lastObservedDiscordRpcEnabled = settings.discordRpcEnabled
            scheduleDiscordGatewaySync()
        }

        // Discord display settings or audio format changed -> re-push without reconnecting
        let newDisplayKey = currentDiscordDisplayKey()
        let formatChanged = (format != lastObservedFormat)
        if newDisplayKey != lastObservedDiscordDisplayKey || formatChanged {
            lastObservedDiscordDisplayKey = newDisplayKey
            lastObservedFormat = format
            if isPlaying {
                pushDiscordPresence()
            }
        }
    }

    // MARK: - Playback Lifecycle Handlers

    private func handlePlayingStateChanged(song: Song?, isPlaying: Bool, wantsPlayback: Bool) {
        if isPlaying, let song {
            let dur = currentDurationMs(for: song)
            if listenBrainzSong?.videoId != song.videoId || listenBrainzStartDate == nil {
                openListenBrainzSession(song: song, positionMs: currentPositionMs(), durationMs: dur)
            } else {
                if listenBrainzLastResumeDate == nil {
                    listenBrainzLastResumeDate = Date()
                }
                if listenBrainzDurationMs == nil { listenBrainzDurationMs = dur }
                submitListenBrainzPlayingNow(song: song, positionMs: currentPositionMs(), durationMs: dur)
            }
            pushDiscordPresence()
        } else if !wantsPlayback || song == nil {
            pauseListenBrainzActiveClock()
            if song == nil {
                finalizeOpenListenIfEligible(ended: false, playedMsOverride: listenBrainzLastPositionMs)
                resetListenBrainzTracking()
            }
            clearDiscordPresence()
        } else {
            pauseListenBrainzActiveClock()
            scheduleBufferingClear()
        }
    }

    private func handleSeekCompleted() {
        if player.isPlaying {
            if let song = player.currentSong, listenBrainzSong?.videoId == song.videoId {
                let pos = currentPositionMs()
                if pos > listenBrainzLastPositionMs {
                    listenBrainzLastPositionMs = pos
                }
            }
            pushDiscordPresence()
        }
    }

    private func handleNaturalTrackEnded(song: Song, elapsedSeconds: Double, durationSeconds: Double) {
        let elapsedMs = Int64(max(0, elapsedSeconds) * 1000.0)
        let durMs = durationSeconds > 0 ? Int64(durationSeconds * 1000.0) : currentDurationMs(for: song)
        if listenBrainzSong?.videoId == song.videoId {
            if listenBrainzDurationMs == nil { listenBrainzDurationMs = durMs }
            finalizeOpenListenIfEligible(ended: true, playedMsOverride: max(elapsedMs, listenBrainzLastPositionMs))
            resetListenBrainzTracking()
        }
    }

    private func handleListenBrainzActivated() {
        guard settings.listenBrainzEnabled else { return }
        if player.isPlaying, let song = player.currentSong {
            let dur = currentDurationMs(for: song)
            if listenBrainzSong?.videoId != song.videoId || listenBrainzStartDate == nil {
                openListenBrainzSession(song: song, positionMs: currentPositionMs(), durationMs: dur)
            } else {
                submitListenBrainzPlayingNow(song: song, positionMs: currentPositionMs(), durationMs: dur)
            }
        }
        Task.detached(priority: .utility) {
            _ = await ListenBrainzClient.shared.flushOutbox()
        }
    }

    // MARK: - ListenBrainz Helpers

    private func openListenBrainzSession(song: Song, positionMs: Int64, durationMs: Int64?) {
        listenBrainzSong = song
        let now = Date()
        listenBrainzStartDate = now
        listenBrainzDurationMs = durationMs
        listenBrainzLastPositionMs = max(0, positionMs)
        listenBrainzAccumulatedPlayedMs = 0
        listenBrainzLastResumeDate = player.isPlaying ? now : nil
        listenBrainzSubmittedCurrent = false
        submitListenBrainzPlayingNow(song: song, positionMs: positionMs, durationMs: durationMs)
    }

    private func pauseListenBrainzActiveClock() {
        guard let resumeDate = listenBrainzLastResumeDate else { return }
        let deltaMs = Int64(max(0, Date().timeIntervalSince(resumeDate)) * 1000.0)
        listenBrainzAccumulatedPlayedMs = ReChordSafeMath.saturatingAdd(listenBrainzAccumulatedPlayedMs, deltaMs)
        listenBrainzLastResumeDate = nil
    }

    private func currentListenBrainzActiveElapsedMs() -> Int64 {
        guard let resumeDate = listenBrainzLastResumeDate else {
            return listenBrainzAccumulatedPlayedMs
        }
        let deltaMs = Int64(max(0, Date().timeIntervalSince(resumeDate)) * 1000.0)
        return ReChordSafeMath.saturatingAdd(listenBrainzAccumulatedPlayedMs, deltaMs)
    }

    private func resetListenBrainzTracking() {
        listenBrainzSong = nil
        listenBrainzStartDate = nil
        listenBrainzDurationMs = nil
        listenBrainzLastPositionMs = 0
        listenBrainzAccumulatedPlayedMs = 0
        listenBrainzLastResumeDate = nil
        listenBrainzSubmittedCurrent = false
    }

    private func submitListenBrainzPlayingNow(song: Song, positionMs: Int64, durationMs: Int64?) {
        guard settings.listenBrainzEnabled else { return }
        let primaryOnly = settings.scrobblePrimaryArtistOnly
        Task.detached(priority: .utility) {
            _ = await ListenBrainzClient.shared.submitPlayingNow(
                song: song,
                positionMs: positionMs,
                durationMsOverride: durationMs,
                primaryArtistOnly: primaryOnly
            )
        }
    }

    private func finalizeOpenListenIfEligible(ended: Bool, playedMsOverride: Int64?) {
        guard settings.listenBrainzEnabled,
              !listenBrainzSubmittedCurrent,
              let song = listenBrainzSong,
              let startDate = listenBrainzStartDate else {
            return
        }
        let durationMs = listenBrainzDurationMs ?? currentDurationMs(for: song)
        let activeElapsedMs = currentListenBrainzActiveElapsedMs()
        let currentPos = (player.currentSong?.videoId == song.videoId) ? currentPositionMs() : 0
        let playedMs = max(playedMsOverride ?? 0, max(currentPos, min(activeElapsedMs, durationMs ?? activeElapsedMs)))
        guard ListenBrainzClient.qualifiesAsListen(ended: ended, playedMs: playedMs, durationMs: durationMs) else {
            return
        }
        listenBrainzSubmittedCurrent = true
        let primaryOnly = settings.scrobblePrimaryArtistOnly
        let endDate = Date()
        Task.detached(priority: .utility) {
            let outcome = await ListenBrainzClient.shared.enqueueAndSubmit(
                song: song,
                startedAt: startDate,
                endedAt: endDate,
                durationMsOverride: durationMs,
                primaryArtistOnly: primaryOnly
            )
            if case .accepted = outcome {
                _ = await ListenBrainzClient.shared.flushOutbox()
            }
        }
    }

    // MARK: - Discord Gateway Lifecycle & Presence Pushing

    private static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func scheduleDiscordGatewaySync() {
        discordLifecycleTask?.cancel()
        let rpcEnabled = settings.discordRpcEnabled
        discordLifecycleTask = Task { @MainActor [weak self] in
            await self?.syncDiscordGateway(rpcEnabled: rpcEnabled)
        }
    }

    private func syncDiscordGateway(rpcEnabled: Bool) async {
        guard isStarted, rpcEnabled else {
            await teardownDiscordGateway()
            return
        }
        let oauthTokens = await DiscordOAuthClient.shared.loadTokens()
        let legacyToken = await DiscordAccountStore.shared.savedToken()
        guard !Task.isCancelled, isStarted else { return }

        let desiredAuthKey: String?
        let token: String
        let useOAuth: Bool
        if let oauthTokens, !oauthTokens.accessToken.isEmpty {
            // Key by refresh token hash (or stable "oauth" bucket) so in-place access-token refresh
            // never tears down an active healthy Gateway session.
            let refreshKey = (oauthTokens.refreshToken?.isEmpty == false)
                ? Self.sha256Hex(oauthTokens.refreshToken!)
                : "session"
            desiredAuthKey = "oauth:\(refreshKey)"
            token = oauthTokens.accessToken
            useOAuth = true
        } else if !legacyToken.isEmpty {
            // Full SHA-256 ensures rotating a revoked token for the same account always reconnects.
            desiredAuthKey = "legacy:\(Self.sha256Hex(legacyToken))"
            token = legacyToken
            useOAuth = false
        } else {
            desiredAuthKey = nil
            token = ""
            useOAuth = false
        }

        guard let desiredAuthKey else {
            await teardownDiscordGateway()
            return
        }

        if let existing = discordGateway, discordGatewayAuthKey == desiredAuthKey {
            let isAlreadyClosed = await existing.isClosed()
            if !isAlreadyClosed {
                return
            }
        }

        await teardownDiscordGateway()
        guard !Task.isCancelled, isStarted, settings.discordRpcEnabled else { return }

        let tokenProvider: (@Sendable () async -> String?)? = if useOAuth {
            { @Sendable in
                guard let current = await DiscordOAuthClient.shared.loadTokens() else { return nil }
                if current.isExpired(), let refresh = current.refreshToken, !refresh.isEmpty {
                    if case .refreshed(let updated) = await DiscordOAuthClient.shared.refreshAccessToken(refreshToken: refresh) {
                        return updated.accessToken
                    }
                }
                return current.accessToken
            }
        } else {
            nil
        }

        let onRefreshToken: (@Sendable (String) async -> DiscordTokenRefreshOutcome)? = if useOAuth {
            { @Sendable _ in
                guard let current = await DiscordOAuthClient.shared.loadTokens(),
                      let refresh = current.refreshToken, !refresh.isEmpty else {
                    return .revoked
                }
                return await DiscordOAuthClient.shared.refreshAccessToken(refreshToken: refresh)
            }
        } else {
            nil
        }

        let gateway = DiscordGatewayClient(
            token: token,
            useOAuthBearer: useOAuth,
            tokenProvider: tokenProvider,
            onRefreshToken: onRefreshToken,
            onUserReady: { @Sendable [weak self] profile in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.settings.discordUsername = profile.username
                    self.settings.discordDisplayName = profile.displayName
                    if let avatarURL = DiscordRPCFormatter.avatarURL(userId: profile.id, avatarHash: profile.avatarHash) {
                        self.settings.discordAvatarHash = avatarURL.absoluteString
                    }
                }
            },
            onAuthFailed: { @Sendable [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    Self.logger.warning("Discord Gateway auth failed (4004); marking session expired")
                    self.discordPresenceUp = false
                    self.discordGateway = nil
                    self.discordGatewayAuthKey = nil
                    NotificationCenter.default.post(name: .rechordDiscordSessionDidExpire, object: nil)
                }
            }
        )
        discordGateway = gateway
        discordGatewayAuthKey = desiredAuthKey
        await gateway.connect()

        if player.isPlaying {
            pushDiscordPresence()
        }
    }

    private func teardownDiscordGateway() async {
        discordClearTask?.cancel()
        discordClearTask = nil
        discordUpdateTask?.cancel()
        discordUpdateTask = nil
        guard let gateway = discordGateway else { return }
        discordGateway = nil
        discordGatewayAuthKey = nil
        let wasUp = discordPresenceUp
        discordPresenceUp = false
        lastDiscordVideoId = nil
        lastDiscordDurationMs = 0
        let status = settings.discordStatus
        await gateway.disconnect(clearFirst: wasUp, status: status)
    }

    private func pushDiscordPresence() {
        guard let gateway = discordGateway,
              settings.discordRpcEnabled,
              let song = player.currentSong else {
            return
        }
        let capturedPositionMs = currentPositionMs()
        let effectiveDurationMs = currentDurationMs(for: song) ?? 0
        let speed = settings.playbackSpeed
        let audioQuality = DiscordRPCFormatter.presenceBottomLine(
            format: player.activeFormat,
            showAudioQuality: settings.discordShowAudioQuality,
            showOutputDevice: settings.discordShowOutputDevice
        )
        let capturedAt = Date()
        let useDetails = settings.discordUseDetails
        let status = settings.discordStatus
        let button1Text = settings.discordButton1Text
        let button1Visible = settings.discordButton1Visible
        let button2Text = settings.discordButton2Text
        let button2Visible = settings.discordButton2Visible
        let activityKind = DiscordActivityKind.fromStored(settings.discordActivityKind)
        let activityName = settings.discordActivityName
        let artworkSource = DiscordArtworkSource.fromStored(settings.discordArtworkSource)
        let localOnly = (settings.appMode == .localOnly)

        discordClearTask?.cancel()
        discordClearTask = nil
        discordUpdateTask?.cancel()
        discordPresenceUp = true
        lastDiscordVideoId = song.videoId
        lastDiscordDurationMs = effectiveDurationMs

        discordUpdateTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(Self.discordPushDebounceSeconds))
            guard !Task.isCancelled else { return }
            let elapsedSinceCaptureMs = max(0, Date().timeIntervalSince(capturedAt)) * 1000.0
            let safeSpeed = (speed.isFinite && speed > 0) ? Double(speed) : 1.0
            let adjustedPosMs = capturedPositionMs + Int64(elapsedSinceCaptureMs * safeSpeed)
            let req = DiscordGatewayUpdateRequest(
                song: song,
                positionMs: adjustedPosMs,
                durationMs: effectiveDurationMs,
                playbackSpeed: speed,
                useDetails: useDetails,
                status: status,
                button1Text: button1Text,
                button1Visible: button1Visible,
                button2Text: button2Text,
                button2Visible: button2Visible,
                activityKind: activityKind,
                activityName: activityName,
                audioQuality: audioQuality,
                artworkSource: artworkSource,
                localOnly: localOnly
            )
            await gateway.updateSong(req)
        }
    }

    private func scheduleBufferingClear() {
        guard discordPresenceUp, discordGateway != nil else { return }
        discordClearTask?.cancel()
        discordClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.bufferingClearDelaySeconds))
            guard let self, !Task.isCancelled, !self.player.isPlaying else { return }
            self.clearDiscordPresence()
        }
    }

    private func clearDiscordPresence() {
        discordClearTask?.cancel()
        discordClearTask = nil
        guard let gateway = discordGateway, discordPresenceUp else { return }
        discordPresenceUp = false
        lastDiscordVideoId = nil
        lastDiscordDurationMs = 0
        discordUpdateTask?.cancel()
        let status = settings.discordStatus
        discordUpdateTask = Task.detached(priority: .utility) {
            await gateway.clearActivity(status: status)
        }
    }

    // MARK: - Helpers

    private func currentPositionMs() -> Int64 {
        let secs = player.clock.currentTime
        guard secs.isFinite && secs > 0 else { return 0 }
        return Int64(secs * 1000.0)
    }

    private func currentDurationMs(for song: Song) -> Int64? {
        if player.clock.duration.isFinite && player.clock.duration > 0 {
            return Int64(player.clock.duration * 1000.0)
        }
        if let dur = song.durationSeconds, dur.isFinite && dur > 0 {
            return Int64(dur * 1000.0)
        }
        return nil
    }

    private func currentDiscordDisplayKey() -> String {
        [
            settings.discordStatus,
            settings.discordActivityKind,
            settings.discordActivityName,
            settings.discordArtworkSource,
            settings.discordUseDetails ? "1" : "0",
            settings.discordShowAudioQuality ? "1" : "0",
            settings.discordShowOutputDevice ? "1" : "0",
            settings.discordButton1Text,
            settings.discordButton1Visible ? "1" : "0",
            settings.discordButton2Text,
            settings.discordButton2Visible ? "1" : "0",
            String(format: "%.2f", settings.playbackSpeed),
            settings.appMode.rawValue,
        ].joined(separator: "|")
    }
}
