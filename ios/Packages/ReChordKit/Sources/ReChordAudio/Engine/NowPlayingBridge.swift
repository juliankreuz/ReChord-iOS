// ReChordAudio — Lock Screen, Control Center, and AirPods integration via MediaPlayer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import MediaPlayer
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

public struct RemoteCommandHandlers: Sendable {
    public let play: @MainActor () -> Void
    public let pause: @MainActor () -> Void
    public let togglePlayPause: @MainActor () -> Void
    public let next: @MainActor () -> Void
    public let previous: @MainActor () -> Void
    public let seek: @MainActor (Double) -> Void

    public init(
        play: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () -> Void,
        togglePlayPause: @escaping @MainActor () -> Void,
        next: @escaping @MainActor () -> Void,
        previous: @escaping @MainActor () -> Void,
        seek: @escaping @MainActor (Double) -> Void
    ) {
        self.play = play
        self.pause = pause
        self.togglePlayPause = togglePlayPause
        self.next = next
        self.previous = previous
        self.seek = seek
    }
}

/// Bridges playback state and remote hardware controls to iOS Lock Screen & Control Center.
@MainActor
public final class NowPlayingBridge {
    private var isConfigured = false
    private nonisolated(unsafe) var commandTokens: [(MPRemoteCommand, Any)] = []
    #if canImport(UIKit)
    private var cachedArtworkSongId: String?
    private var cachedArtwork: MPMediaItemArtwork?
    #endif

    /// Optional closure consulted before publishing Now Playing updates to Apple Watch.
    public var watchSyncEnabledProvider: (@MainActor () -> Bool)?
    /// Optional closure consulted before including lyrics in Apple Watch Now Playing payloads.
    public var watchShowLyricsProvider: (@MainActor () -> Bool)?

    public init() {}

    deinit {
        for (command, token) in commandTokens {
            command.removeTarget(token)
        }
        commandTokens.removeAll()
    }

    public func configureRemoteCommands(_ handlers: RemoteCommandHandlers) {
        guard !isConfigured else { return }
        isConfigured = true
        #if os(iOS)
        UIApplication.shared.beginReceivingRemoteControlEvents()
        #endif
        commandTokens = Self.registerRemoteCommands(on: MPRemoteCommandCenter.shared(), handlers: handlers)
        AppleWatchBridge.shared.onRemoteCommand = { command in
            switch command {
            case "play": handlers.play()
            case "pause": handlers.pause()
            case "togglePlayPause": handlers.togglePlayPause()
            case "next": handlers.next()
            case "previous": handlers.previous()
            default: break
            }
        }
    }

    public func unregisterRemoteCommands() {
        guard isConfigured else { return }
        isConfigured = false
        for (command, token) in commandTokens {
            command.removeTarget(token)
        }
        commandTokens.removeAll()
        AppleWatchBridge.shared.onRemoteCommand = nil
        #if os(iOS)
        UIApplication.shared.endReceivingRemoteControlEvents()
        #endif
    }

    /// Registers `MPRemoteCommandCenter` target blocks strictly outside `@MainActor` isolation so
    /// MediaRemote XPC callbacks delivered off the main thread never trigger Swift 6 queue assertions.
    @discardableResult
    nonisolated internal static func registerRemoteCommands(
        on center: MPRemoteCommandCenter,
        handlers: RemoteCommandHandlers
    ) -> [(MPRemoteCommand, Any)] {
        var tokens: [(MPRemoteCommand, Any)] = []

        center.playCommand.isEnabled = true
        tokens.append((center.playCommand, center.playCommand.addTarget { _ in
            Task { @MainActor in handlers.play() }
            return .success
        }))

        center.pauseCommand.isEnabled = true
        tokens.append((center.pauseCommand, center.pauseCommand.addTarget { _ in
            Task { @MainActor in handlers.pause() }
            return .success
        }))

        center.togglePlayPauseCommand.isEnabled = true
        tokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in handlers.togglePlayPause() }
            return .success
        }))

        center.nextTrackCommand.isEnabled = true
        tokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in handlers.next() }
            return .success
        }))

        center.previousTrackCommand.isEnabled = true
        tokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in handlers.previous() }
            return .success
        }))

        center.changePlaybackPositionCommand.isEnabled = true
        tokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = posEvent.positionTime
            Task { @MainActor in handlers.seek(target) }
            return .success
        }))

        return tokens
    }

    public func updateNowPlaying(
        song: Song?,
        elapsedSeconds: Double,
        durationSeconds: Double,
        isPlaying: Bool,
        playbackRate: Double = 1.0,
        artworkData: Data? = nil
    ) {
        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let song else {
            #if canImport(UIKit)
            cachedArtworkSongId = nil
            cachedArtwork = nil
            #endif
            infoCenter.nowPlayingInfo = nil
            if watchSyncEnabledProvider?() ?? true {
                AppleWatchBridge.shared.syncNowPlaying(
                    song: nil,
                    isPlaying: false,
                    positionSeconds: 0,
                    durationSeconds: 0
                )
            }
            #if os(macOS)
            infoCenter.playbackState = .stopped
            #endif
            return
        }

        var resolvedArtwork: Any? = nil
        #if canImport(UIKit)
        if cachedArtworkSongId != song.videoId {
            cachedArtworkSongId = song.videoId
            cachedArtwork = nil
        }
        if let artworkData, let image = UIImage(data: artworkData) {
            let art = Self.makeArtwork(image: image)
            cachedArtwork = art
            resolvedArtwork = art
        } else if let existing = cachedArtwork {
            resolvedArtwork = existing
        }
        #endif

        infoCenter.nowPlayingInfo = Self.buildNowPlayingInfo(
            song: song,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds,
            isPlaying: isPlaying,
            playbackRate: playbackRate,
            artwork: resolvedArtwork
        )
        if watchSyncEnabledProvider?() ?? true {
            AppleWatchBridge.shared.syncNowPlaying(
                song: song,
                isPlaying: isPlaying,
                positionSeconds: elapsedSeconds,
                durationSeconds: durationSeconds,
                includeLyrics: watchShowLyricsProvider?() ?? true
            )
        }
        #if os(macOS)
        infoCenter.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    /// Clears the cached Lock Screen / Dynamic Island artwork so metadata/cover-art edits take effect immediately.
    public func invalidateArtworkCache() {
        #if canImport(UIKit)
        cachedArtworkSongId = nil
        cachedArtwork = nil
        #endif
    }

    /// Builds the complete `MPNowPlayingInfoCenter` dictionary including media type, default rate,
    /// and live-stream flags required by iOS Dynamic Island, Lock Screen, and Control Center.
    nonisolated internal static func buildNowPlayingInfo(
        song: Song,
        elapsedSeconds: Double,
        durationSeconds: Double,
        isPlaying: Bool,
        playbackRate: Double = 1.0,
        artwork: Any? = nil
    ) -> [String: Any] {
        let safeElapsed = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
        let safeDuration = durationSeconds.isFinite ? max(0, durationSeconds) : 0
        let safeRate = (playbackRate.isFinite && playbackRate > 0) ? playbackRate : 1.0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: safeElapsed,
            MPMediaItemPropertyPlaybackDuration: safeDuration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? safeRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let album = song.albumName, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        return info
    }

    #if canImport(UIKit)
    /// Builds `MPMediaItemArtwork` strictly outside `@MainActor` isolation so Lock Screen / Control
    /// Center artwork requests on background XPC threads never trigger Swift 6 queue assertions.
    nonisolated internal static func makeArtwork(image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    #endif
}
