// ReChordCore — Full-playlist context preservation when playing in-playlist search results.
// Exact 1:1 parity with Android DetailRowsAndShelves.kt `resolveDetailTrackPlayback`.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// An indexed entry pairing a song with its original index in the unfiltered playlist/folder.
public struct DetailIndexedSong: Sendable, Equatable {
    public let index: Int
    public let song: Song

    public init(index: Int, song: Song) {
        self.index = index
        self.song = song
    }
}

/// Resolves the playback queue and start index when tapping a row inside a detail list.
///
/// When `preserveFullContext` is true (e.g. searching inside any online, downloaded,
/// imported, or local playlist/folder), tapping a search hit queues `fullSongs` starting
/// at the tapped track's exact position in `fullSongs` rather than truncating the queue
/// to only the narrowed search matches.
public enum DetailTrackPlaybackResolver {
    public static func resolve(
        fullSongs: [Song],
        displayedSongs: [Song],
        matches: [DetailIndexedSong],
        tappedIndex: Int,
        preserveFullContext: Bool
    ) -> (songs: [Song], startIndex: Int) {
        guard preserveFullContext,
              tappedIndex >= 0,
              tappedIndex < displayedSongs.count else {
            return (displayedSongs, tappedIndex)
        }
        let tapped = displayedSongs[tappedIndex]
        let sameEntry: (Song) -> Bool = { candidate in
            candidate.videoId == tapped.videoId && candidate.setVideoId == tapped.setVideoId
        }

        // Only map back via `matches` when `displayedSongs` matches `matches` element-for-element.
        guard matches.count == displayedSongs.count,
              sameEntry(matches[tappedIndex].song) else {
            return (displayedSongs, tappedIndex)
        }

        let candidateIndex = matches[tappedIndex].index
        if candidateIndex >= 0, candidateIndex < fullSongs.count, sameEntry(fullSongs[candidateIndex]) {
            return (fullSongs, candidateIndex)
        }
        if let fallbackIndex = fullSongs.firstIndex(where: sameEntry) {
            return (fullSongs, fallbackIndex)
        }
        return (displayedSongs, tappedIndex)
    }

    /// Convenience overload for views that filter `fullSongs` directly into `displayedSongs`
    /// without storing a separate `[DetailIndexedSong]` array.
    public static func resolve(
        fullSongs: [Song],
        displayedSongs: [Song],
        tappedIndex: Int,
        preserveFullContext: Bool
    ) -> (songs: [Song], startIndex: Int) {
        guard preserveFullContext,
              tappedIndex >= 0,
              tappedIndex < displayedSongs.count else {
            return (displayedSongs, tappedIndex)
        }
        let tapped = displayedSongs[tappedIndex]
        let sameEntry: (Song) -> Bool = { candidate in
            candidate.videoId == tapped.videoId && candidate.setVideoId == tapped.setVideoId
        }
        // Count how many matching occurrences appeared at or before `tappedIndex` in `displayedSongs`
        // so tapping the 2nd occurrence of a duplicate track in a playlist resolves to the 2nd occurrence in `fullSongs`.
        var occurrenceRank = 0
        for i in 0..<tappedIndex where sameEntry(displayedSongs[i]) {
            occurrenceRank += 1
        }
        var seen = 0
        for (idx, candidate) in fullSongs.enumerated() where sameEntry(candidate) {
            if seen == occurrenceRank {
                return (fullSongs, idx)
            }
            seen += 1
        }
        if let fallbackIndex = fullSongs.firstIndex(where: sameEntry) {
            return (fullSongs, fallbackIndex)
        }
        return (displayedSongs, tappedIndex)
    }
}
