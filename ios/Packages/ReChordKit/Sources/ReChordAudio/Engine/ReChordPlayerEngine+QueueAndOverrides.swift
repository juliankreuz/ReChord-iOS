// ReChordPlayerEngine — Local-Only policy, queue controls, quality overrides & media conversion.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    // MARK: - Local Only Mode Policy (Android QueueAutoplay.kt Parity)

    /// Returns true if `song` can be played in Local Only mode without online streaming catalogs
    /// (local library files, downloaded offline copies, or user-configured personal LAN/self-hosted servers).
    public static func isLocallyPlayable(_ song: Song) -> Bool {
        if song.sourceKind == .jellyfin || song.sourceKind == .webdav || song.sourceKind == .smb {
            return true
        }
        guard let url = song.localURL else { return false }
        return url.isFileURL
    }

    var isLocalOnlyMode: Bool {
        settings.appMode == .localOnly
    }

    /// Immediately kills active playback and purges online tracks when switching to Local Only mode.
    public func purgeOnlineTracksForLocalOnlyMode() {
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        preloadNextTask?.cancel()
        preloadNextTask = nil
        streamCacheTask?.cancel()
        streamCacheTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        videoResolveTask?.cancel()
        videoResolveTask = nil
        isUpgradingQuality = false

        let previousSong = currentSong
        let previousWasOnline = previousSong.map { !Self.isLocallyPlayable($0) } ?? false
        let keptItems = queue.items.filter { song in
            song.queueTier != .autoplay && Self.isLocallyPlayable(song)
        }

        // Always kill active audio playback when switching to Local Only mode so music
        // never keeps playing in the background across mode transitions.
        stop()
        lastError = nil

        if keptItems.isEmpty {
            queue = QueueState(repeatMode: queue.repeatMode)
            schedulePersistQueue(immediate: true)
            return
        }

        let newIndex: Int
        if let previousSong,
           !previousWasOnline,
           let survivingIdx = keptItems.firstIndex(where: { $0.id == previousSong.id }) {
            newIndex = survivingIdx
        } else {
            newIndex = 0
        }

        queue = QueueState(
            items: keptItems,
            currentIndex: newIndex,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode
        )

        if let surviving = currentSong {
            clock.reset(duration: surviving.durationSeconds ?? 0)
            updateNowPlayingMetadata()
        }
        reconcileStopAfterTrackWithQueue()
        refreshAutomixPlanIfNeeded()
        schedulePersistQueue(immediate: true)
    }

    // MARK: - Queue & Transport Controls

    /// Plays a single tapped track (e.g. from Search) without dumping unrelated search results into the queue.
    /// Mirrors Android `AppPlaybackActions.playRadio` -> `QueueTimeline.buildOneOffQueue`:
    /// keeps `[tappedSong] + upcoming user-queued tracks`, then relies on autoplay radio (`preferAudio = !song.isVideo`).
    public func playOneOff(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        pendingRestoredStartOffset = nil
        queue = QueueEngine.buildOneOffQueue(from: queue, tappedSong: song)
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        loadAndPlayCurrent()
    }

    public func playCollection(_ songs: [Song], startIndex: Int = 0, shuffle: Bool = false) {
        let effectiveSongs: [Song]
        let effectiveStartIndex: Int
        if isLocalOnlyMode {
            let targetId = songs.indices.contains(startIndex) ? songs[startIndex].id : nil
            let localOnly = songs.filter(Self.isLocallyPlayable)
            guard !localOnly.isEmpty else {
                lastError = "Online streaming is disabled in Local Only mode."
                return
            }
            effectiveSongs = localOnly
            if let targetId, let matchedIdx = localOnly.firstIndex(where: { $0.id == targetId }) {
                effectiveStartIndex = matchedIdx
            } else {
                effectiveStartIndex = 0
            }
        } else {
            effectiveSongs = songs
            effectiveStartIndex = startIndex
        }
        pendingRestoredStartOffset = nil
        let effectiveShuffle = shuffle || (!settings.playResetsShuffle && queue.isShuffled)
        queue = QueueEngine.startContext(
            songs: effectiveSongs,
            startIndex: effectiveStartIndex,
            shuffle: effectiveShuffle,
            repeatMode: queue.repeatMode
        )
        applySmartQueueOrderingIfEligible()
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        loadAndPlayCurrent()
    }

    public func playNext(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        let wasEmpty = queue.currentSong == nil
        queue = QueueEngine.playNext(song, in: queue)
        schedulePersistQueue()
        if wasEmpty {
            loadAndPlayCurrent()
        } else {
            refreshAutomixPlanIfNeeded()
        }
    }

    public func addToQueue(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        let wasEmpty = queue.currentSong == nil
        queue = QueueEngine.addToQueue(song, in: queue)
        schedulePersistQueue()
        if wasEmpty {
            loadAndPlayCurrent()
        } else {
            refreshAutomixPlanIfNeeded()
        }
    }

    public func removeFromQueue(at index: Int) {
        let removedCurrent = (index == queue.currentIndex)
        queue = QueueEngine.remove(at: index, in: queue)
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        if removedCurrent {
            pendingRestoredStartOffset = nil
            if queue.currentSong != nil {
                loadAndPlayCurrent()
            } else {
                stop()
            }
        } else {
            refreshAutomixPlanIfNeeded()
        }
    }

    /// Convenience overload removing all queue entries matching `song` (by local path when local, or `videoId`).
    public func removeSongsFromQueue(matching song: Song) {
        if let localPath = song.localURL?.standardizedFileURL.path {
            removeSongsFromQueue { candidate in
                candidate.localURL?.standardizedFileURL.path == localPath
                    && candidate.cueStartSeconds == song.cueStartSeconds
                    && candidate.cueEndSeconds == song.cueEndSeconds
            }
        } else {
            let targetId = song.videoId
            removeSongsFromQueue { $0.videoId == targetId }
        }
    }

    /// Removes all queue entries matching `predicate` in reverse index order, stopping or advancing safely if current was removed.
    public func removeSongsFromQueue(matching predicate: (Song) -> Bool) {
        let indices = queue.items.enumerated().compactMap { predicate($0.element) ? $0.offset : nil }
        guard !indices.isEmpty else { return }
        let removedCurrent = queue.currentIndex.map { indices.contains($0) } ?? false
        for idx in indices.sorted(by: >) {
            queue = QueueEngine.remove(at: idx, in: queue)
        }
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        if removedCurrent {
            pendingRestoredStartOffset = nil
            if queue.currentSong != nil {
                loadAndPlayCurrent()
            } else {
                stop()
            }
        } else {
            refreshAutomixPlanIfNeeded()
        }
    }

    /// Returns true if `song` is currently playing from an upgraded add-on source or marked as upgraded.
    public func isTrackUpgraded(_ song: Song) -> Bool {
        if currentSong?.videoId == song.videoId {
            if manualQualityOverrides[song.videoId] == .original { return false }
            return activeStreamSourceKind == .addon || activeStreamSourceKind == .qobuz || manualQualityOverrides[song.videoId] == .upgraded
        }
        return manualQualityOverrides[song.videoId] == .upgraded
    }

    /// Manually upgrades `song` to an add-on lossless/high-res stream when available.
    /// If `song` is currently playing, swaps seamlessly at the active playback position.
    public func upgradeQuality(for song: Song) {
        guard !isLocalOnlyMode, song.localURL == nil, song.isYouTubeTrack,
              let upgrader = seamlessUpgradeResolver else { return }
        if manualQualityOverrides[song.videoId] == .original {
            manualQualityOverrides.removeValue(forKey: song.videoId)
        }
        if currentSong?.videoId == song.videoId {
            seamlessUpgradeTask?.cancel()
            seamlessUpgradeTask = nil
            scheduleSeamlessUpgrade(
                for: song,
                loadGeneration: trackLoadGeneration,
                upgrader: upgrader,
                manualRequest: true
            )
        } else {
            playCollection([song], startIndex: 0, shuffle: false)
            if currentSong?.videoId == song.videoId {
                seamlessUpgradeTask?.cancel()
                seamlessUpgradeTask = nil
                scheduleSeamlessUpgrade(
                    for: song,
                    loadGeneration: trackLoadGeneration,
                    upgrader: upgrader,
                    manualRequest: true
                )
            }
        }
    }

    /// Reverts `song` back to its original YouTube audio source, clearing any cached add-on upgrade.
    public func revertToOriginal(for song: Song) {
        manualQualityOverrides[song.videoId] = .original
        streamCacheTask?.cancel()
        streamCacheTask = nil
        let targetVideoId = song.videoId
        Task {
            await StreamAudioCache.shared.remove(videoId: targetVideoId)
        }
        guard currentSong?.videoId == song.videoId else { return }
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        isUpgradingQuality = false
        guard let fallback = remoteFallbackStreamResolver else { return }
        let loadGen = trackLoadGeneration
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let original = try await fallback(song)
                guard !Task.isCancelled,
                      !self.isLocalOnlyMode,
                      self.trackLoadGeneration == loadGen,
                      self.currentSong?.videoId == song.videoId else { return }
                let resumePos = self.clock.currentTime
                let wasPlaying = self.wantsPlayback
                let activeSeamless = self.isPlaying && self.wantsPlayback
                await self.activateAndPlayRemote(
                    resolved: original,
                    for: song,
                    startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                    notifyStarted: false,
                    autoPlay: wasPlaying,
                    loadGeneration: loadGen,
                    seamlessUpgrade: activeSeamless
                )
            } catch {
                Self.logger.warning("Revert to original failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Converts an online YouTube track between Audio and Music Video mode.
    /// Returns true if the track is now in Video mode, false if in Audio mode.
    @discardableResult
    public func convertTrackMediaMode(for song: Song, toVideo: Bool) async -> Bool {
        guard !isLocalOnlyMode, song.isYouTubeTrack else { return false }
        guard !isConvertingMediaVersion else { return videoDisplayRequested }
        isConvertingMediaVersion = true
        defer { isConvertingMediaVersion = false }

        let wasCurrent = currentSong?.videoId == song.videoId
        let loadGen = trackLoadGeneration

        let convertedCandidate: Song
        if let converter = trackVersionConverter, let resolved = await converter(song, toVideo) {
            convertedCandidate = resolved
        } else {
            convertedCandidate = Song(
                videoId: song.videoId,
                title: song.title,
                artist: song.artist,
                thumbnailURL: song.thumbnailURL,
                durationSeconds: song.durationSeconds,
                artistId: song.artistId,
                artists: song.artists,
                albumId: song.albumId,
                albumName: song.albumName,
                albumArtist: song.albumArtist,
                genre: song.genre,
                trackNumber: song.trackNumber,
                discNumber: song.discNumber,
                year: song.year,
                isVideo: toVideo,
                isVideoOrigin: song.isVideoOrigin,
                isExplicit: song.isExplicit,
                setVideoId: song.setVideoId,
                queueTier: song.queueTier,
                queueEntryId: song.queueEntryId,
                radioName: song.radioName,
                localURL: song.localURL,
                sourceKind: song.sourceKind
            )
        }

        guard !isLocalOnlyMode else { return false }
        if wasCurrent && (trackLoadGeneration != loadGen || currentSong?.videoId != song.videoId) {
            return videoDisplayRequested
        }

        let wasInQueue = queue.items.contains(where: { $0.videoId == song.videoId })
        // Update matching queue items in place while preserving queueEntryId & tier.
        if wasInQueue {
            let updatedItems = queue.items.map { item -> Song in
                guard item.videoId == song.videoId else { return item }
                return Song(
                    videoId: convertedCandidate.videoId,
                    title: convertedCandidate.title,
                    artist: convertedCandidate.artist,
                    thumbnailURL: convertedCandidate.thumbnailURL ?? item.thumbnailURL,
                    durationSeconds: convertedCandidate.durationSeconds ?? item.durationSeconds,
                    artistId: convertedCandidate.artistId ?? item.artistId,
                    artists: convertedCandidate.artists.isEmpty ? item.artists : convertedCandidate.artists,
                    albumId: convertedCandidate.albumId ?? item.albumId,
                    albumName: convertedCandidate.albumName ?? item.albumName,
                    albumArtist: convertedCandidate.albumArtist ?? item.albumArtist,
                    genre: convertedCandidate.genre ?? item.genre,
                    trackNumber: item.trackNumber,
                    discNumber: item.discNumber,
                    year: item.year,
                    isVideo: toVideo,
                    isVideoOrigin: toVideo,
                    isExplicit: convertedCandidate.isExplicit || item.isExplicit,
                    setVideoId: item.setVideoId,
                    queueTier: item.queueTier,
                    queueEntryId: item.queueEntryId,
                    radioName: item.radioName,
                    localURL: item.localURL,
                    sourceKind: convertedCandidate.sourceKind
                )
            }
            queue = QueueState(
                items: updatedItems,
                currentIndex: queue.currentIndex,
                isShuffled: queue.isShuffled,
                repeatMode: queue.repeatMode,
                unshuffledContextOrder: queue.unshuffledContextOrder
            )
        }

        if wasCurrent {
            if convertedCandidate.videoId == song.videoId {
                setVideoDisplayActive(toVideo)
                if !toVideo,
                   activeStreamSourceKind == .youtube,
                   settings.seamlessQualityUpgrade,
                   manualQualityOverrides[song.videoId] != .original,
                   let upgrader = seamlessUpgradeResolver {
                    scheduleSeamlessUpgrade(for: convertedCandidate, loadGeneration: trackLoadGeneration, upgrader: upgrader)
                }
            } else {
                videoDisplayRequested = toVideo
                loadAndPlayCurrent()
            }
        } else if !wasInQueue {
            videoDisplayRequested = toVideo
            playCollection([convertedCandidate], startIndex: 0, shuffle: false)
        }
        return toVideo
    }

    public func moveQueueItem(from source: Int, to destination: Int) {
        queue = QueueEngine.move(from: source, to: destination, in: queue)
        reconcileStopAfterTrackWithQueue()
        refreshAutomixPlanIfNeeded()
        schedulePersistQueue()
    }

    public func jumpToQueueIndex(_ index: Int) {
        guard queue.items.indices.contains(index) else { return }
        pendingRestoredStartOffset = nil
        queue.currentIndex = index
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        loadAndPlayCurrent()
    }

    public func toggleShuffle() {
        queue = QueueEngine.toggleShuffle(in: queue)
        reconcileStopAfterTrackWithQueue()
        refreshAutomixPlanIfNeeded()
        schedulePersistQueue()
    }

    public func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        refreshAutomixPlanIfNeeded()
        schedulePersistQueue()
    }

    public func clearQueue() {
        guard let current = queue.currentSong else {
            queue = QueueState(items: [], currentIndex: 0, isShuffled: false, repeatMode: queue.repeatMode)
            reconcileStopAfterTrackWithQueue()
            refreshAutomixPlanIfNeeded()
            schedulePersistQueue(immediate: true)
            return
        }
        queue = QueueState(
            items: [current],
            currentIndex: 0,
            isShuffled: false,
            repeatMode: queue.repeatMode
        )
        reconcileStopAfterTrackWithQueue()
        refreshAutomixPlanIfNeeded()
        schedulePersistQueue(immediate: true)
    }

    /// Updates metadata for any queued or currently playing local tracks after tag/artwork edits
    /// without interrupting playback or changing queue order/tiers.
    public func refreshMetadataInQueue(for updatedSongs: [Song]) {
        guard !updatedSongs.isEmpty, !queue.items.isEmpty else { return }
        let byId = Dictionary(updatedSongs.map { ($0.videoId, $0) }, uniquingKeysWith: { _, latest in latest })
        var didChange = false
        let mappedItems = queue.items.map { item -> Song in
            guard let updated = byId[item.videoId] else { return item }
            didChange = true
            var replacement = updated
            replacement.queueTier = item.queueTier
            replacement.queueEntryId = item.queueEntryId
            return replacement
        }
        guard didChange else { return }
        queue = QueueState(
            items: mappedItems,
            currentIndex: queue.currentIndex,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode,
            unshuffledContextOrder: queue.unshuffledContextOrder
        )
        if let currentId = currentSong?.videoId, byId[currentId] != nil {
            cachedNowPlayingArtworkSongId = nil
            nowPlayingBridge.invalidateArtworkCache()
        }
        updateNowPlayingMetadata()
        schedulePersistQueue(fromUserMutation: false)
    }

}
