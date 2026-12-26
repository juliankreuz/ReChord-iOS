import Foundation

/// App appearance theme.
public enum AppThemePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case amoled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        case .amoled: return "AMOLED Black"
        }
    }
}

/// ReChord operating mode matching Android `AppMode` (`ONLINE_AND_LOCAL` / `LOCAL_ONLY`).
public enum AppMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case onlineAndLocal
    case localOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onlineAndLocal: return "Online & Local"
        case .localOnly: return "Local Only"
        }
    }
}

/// Streaming audio quality ceiling (matching Android `AudioQuality` 4-rung ladder).
public enum StreamingAudioQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case lossless
    case high
    case medium
    case low

    public var id: String { rawValue }

    /// Best-first ordering for picker screens, matching Android `AudioQuality.entries.reversed()`.
    public static var bestFirst: [StreamingAudioQuality] {
        [.lossless, .high, .medium, .low]
    }

    /// Backward-compatible decoder mapping legacy `"auto"` values cleanly to `.lossless`.
    public static func fromStored(_ raw: String?) -> StreamingAudioQuality? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "lossless", "auto": return .lossless
        case "high": return .high
        case "medium", "normal": return .medium
        case "low": return .low
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let resolved = Self.fromStored(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown StreamingAudioQuality value: \(raw)"
            )
        }
        self = resolved
    }

    public var displayName: String {
        switch self {
        case .lossless: return "Lossless"
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }

    public var shortLabel: String { displayName }

    public var detail: String {
        switch self {
        case .lossless: return "Your addons, bit-exact where available"
        case .high: return "Up to 320 kbps where available, YouTube fallback"
        case .medium: return "Best available · ~171 kbps Opus"
        case .low: return "~64 kbps · smallest download"
        }
    }

    public var hourlyEstimate: String {
        switch self {
        case .lossless: return "300+ MB/hr"
        case .high: return "144 MB/hr"
        case .medium: return "77 MB/hr"
        case .low: return "29 MB/hr"
        }
    }

    public var permitsLossless: Bool {
        self == .lossless
    }

    public var maxKbps: Int {
        switch self {
        case .lossless, .high: return Int.max
        case .medium: return 171
        case .low: return 64
        }
    }
}

/// Offline download quality ceiling matching Android `DownloadQuality`.
public enum DownloadQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case standard
    case high
    case lossless

    public var id: String { rawValue }

    /// Best-first ordering for picker menus, matching Android `DownloadQuality.entries.reversed()`.
    public static var bestFirst: [DownloadQuality] {
        [.lossless, .high, .standard]
    }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .high: return "High"
        case .lossless: return "Lossless"
        }
    }

    public var detail: String {
        switch self {
        case .standard: return "~128 kbps · fits more on the device"
        case .high: return "Best audio on offer; source quality first"
        case .lossless: return "Bit-exact if a source has it, best lossy if not"
        }
    }

    /// Rough per-track storage footprint for a four-minute song.
    public var perTrackEstimate: String {
        switch self {
        case .standard: return "~4 MB"
        case .high: return "~8 MB"
        case .lossless: return "~35 MB"
        }
    }

    /// Ceiling for lossy stream selection (`Int.max` means highest available).
    public var maxKbps: Int {
        switch self {
        case .standard: return 128
        case .high, .lossless: return Int.max
        }
    }

    /// Whether a bit-exact lossless source should be preferred over a lossy stream.
    public var keepsLossless: Bool {
        self == .lossless
    }
}

/// Download storage location policy matching Android `DownloadSaveMode`.
public enum DownloadSaveMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case documentsFiles
    case customFolder
    case appPrivate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .documentsFiles: return "ReChord Files"
        case .customFolder: return "Custom Folder"
        case .appPrivate: return "App Private"
        }
    }

    public var detail: String {
        switch self {
        case .documentsFiles: return "Visible in the Files app under On My iPhone › ReChord"
        case .customFolder: return "Save into any folder chosen in the Files app"
        case .appPrivate: return "Kept inside ReChord only (hidden from Files)"
        }
    }
}

/// ReplayGain loudness mode matching Android `ReplayGainMode`.
public enum ReplayGainMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case track
    case album
    case smart

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .track: return "Track Gain"
        case .album: return "Album Gain"
        case .smart: return "Smart"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .track: return "Track"
        case .album: return "Album"
        case .smart: return "Smart"
        }
    }

    public var localizationKey: String {
        switch self {
        case .off: return "replaygain_off"
        case .track: return "replaygain_track"
        case .album: return "replaygain_album"
        case .smart: return "replaygain_smart"
        }
    }

    public static func fromStored(_ raw: String?) -> ReplayGainMode? {
        guard let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !token.isEmpty else {
            return nil
        }
        switch token {
        case "off": return .off
        case "track": return .track
        case "album": return .album
        case "smart": return .smart
        default: return nil
        }
    }
}

/// Keep screen awake policy matching Android `KeepScreenOnMode`.
public enum KeepScreenOnMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case nowPlaying
    case always

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .nowPlaying: return "In Now Playing"
        case .always: return "Always On"
        }
    }
}

/// Whether Local Music has been configured and how it scans storage (Android `LocalMusicScanMode` parity).
public enum LocalMusicScanMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case notConfigured
    case allFolders
    case specificFolders

    public var id: String { rawValue }
}

/// Local Music browser layout style matching Android `LocalMusicLayout`.
public enum LocalMusicLayout: String, Codable, Sendable, CaseIterable, Identifiable {
    case hub
    case tabs

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .hub: return "local_music_layout_hub"
        case .tabs: return "local_music_layout_tabs"
        }
    }

    public var displayName: String {
        switch self {
        case .hub: return "Menu"
        case .tabs: return "Tabs"
        }
    }
}

/// The 12 customizable Local Music categories matching Android `LocalFolderTab` / `LocalMusicHub.kt`.
public enum LocalMusicCategory: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case songs
    case hiRes
    case albums
    case artists
    case albumArtists
    case genres
    case years
    case folders
    case playlists
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .songs: return "songs"
        case .hiRes: return "local_tab_hi_res"
        case .albums: return "albums"
        case .artists: return "artists"
        case .albumArtists: return "local_album_artists"
        case .genres: return "local_tab_genres"
        case .years: return "local_tab_years"
        case .folders: return "folders"
        case .playlists: return "playlists"
        case .recentlyAdded: return "local_recently_added"
        case .recentlyPlayed: return "local_recently_played"
        case .mostPlayed: return "local_most_played"
        }
    }

    public var displayName: String {
        switch self {
        case .songs: return "Songs"
        case .hiRes: return "Hi-Res"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .albumArtists: return "Album Artists"
        case .genres: return "Genres"
        case .years: return "Years"
        case .folders: return "Folders"
        case .playlists: return "Playlists"
        case .recentlyAdded: return "Recently Added"
        case .recentlyPlayed: return "Recently Played"
        case .mostPlayed: return "Most Played"
        }
    }

    public var systemImage: String {
        switch self {
        case .songs: return "music.note"
        case .hiRes: return "hifispeaker"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .albumArtists: return "person.2"
        case .genres: return "guitars"
        case .years: return "calendar"
        case .folders: return "folder"
        case .playlists: return "music.note.list"
        case .recentlyAdded: return "calendar.badge.plus"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .mostPlayed: return "chart.bar.fill"
        }
    }

    /// Whether this category displays grouped collections that support List / Grid switching.
    public var supportsGridView: Bool {
        switch self {
        case .albums, .artists, .albumArtists, .genres, .years, .folders, .playlists:
            return true
        case .songs, .hiRes, .recentlyAdded, .recentlyPlayed, .mostPlayed:
            return false
        }
    }
}

/// List vs. Grid display preference for Local Music collection tabs (Android `LocalViewMode` parity).
public enum LocalViewMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case list
    case grid

    public var id: String { rawValue }

    public var toggled: LocalViewMode {
        self == .list ? .grid : .list
    }
}

/// Article ignoring policy when sorting local titles/artists.
public enum LocalIgnoreArticlesMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case the
    case common

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .none: return "local_ignore_articles_off"
        case .the: return "local_ignore_articles_the"
        case .common: return "local_ignore_articles_all"
        }
    }

    public var displayName: String {
        switch self {
        case .none: return "Off"
        case .the: return "The"
        case .common: return "The, A, An"
        }
    }
}

/// Sleep timer selection preset matching Android `SongActionsMenu` `SleepTimerPicker`
/// and Queue "Stop after this track" (#137).
public enum SleepTimerPreset: Equatable, Sendable {
    case off
    case endOfTrack
    case afterQueueEntry(entryId: String, title: String)
    case minutes(Int)

    public static let minuteOptions: [Int] = [5, 10, 15, 30, 45, 60]
}

/// Who can see a YouTube Music playlist (Android `PlaylistPrivacy` parity).
public enum PlaylistPrivacy: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case `private` = "PRIVATE"
    case unlisted = "UNLISTED"
    case `public` = "PUBLIC"

    public var id: String { rawValue }

    /// Exact YouTube Music InnerTube `privacyStatus` API value.
    public var apiValue: String { rawValue }

    /// Localization key in `Localizable.xcstrings`.
    public var localizationKey: String {
        switch self {
        case .private: return "playlist_privacy_private"
        case .unlisted: return "playlist_privacy_unlisted"
        case .public: return "playlist_privacy_public"
        }
    }

    /// English fallback display label.
    public var fallbackLabel: String {
        switch self {
        case .private: return "Private"
        case .unlisted: return "Unlisted"
        case .public: return "Public"
        }
    }

    /// SF Symbol matching Android `PlaylistPrivacy.icon`.
    public var systemImage: String {
        switch self {
        case .private: return "lock"
        case .unlisted: return "link"
        case .public: return "globe"
        }
    }
}

/// Typeface rendering preference matching Android `AppFont`.
public enum AppFontStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case legacy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .legacy: return "Legacy"
        }
    }

    public var detail: String {
        switch self {
        case .default: return "Lighter weights and open spacing"
        case .legacy: return "Tighter tracking and heavier weights"
        }
    }
}

/// Fast-scroll rail style for Local Music & Library lists matching Android `LibraryScrollStyle`.
public enum LibraryScrollStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case alphabet
    case scrollBar

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .alphabet: return "A–Z"
        case .scrollBar: return "Scroll bar"
        }
    }
}

/// iOS-native alternate app icons (squircle variants matching Android's non-OEM ReChord icons).
public enum AppIconOption: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default` = "default"
    case monochrome = "AppIconMonochrome"
    case liquidGlass = "AppIconLiquidGlass"
    case liquidGlassDark = "AppIconLiquidGlassDark"
    case liquidGlassClear = "AppIconLiquidGlassClear"
    case liquidGlassClearDark = "AppIconLiquidGlassClearDark"
    case neonSilver = "AppIconNeonSilver"
    case neonCyan = "AppIconNeonCyan"
    case neonViolet = "AppIconNeonViolet"

    public var id: String { rawValue }

    /// Value passed to `UIApplication.shared.setAlternateIconName(_:)` (`nil` restores the primary icon).
    public var alternateIconName: String? {
        self == .default ? nil : rawValue
    }

    /// Preview asset name bundled in `Assets.xcassets` for the in-app icon picker grid.
    public var previewImageName: String {
        switch self {
        case .default: return "AppIconPreviewDefault"
        case .monochrome: return "AppIconPreviewMonochrome"
        case .liquidGlass: return "AppIconPreviewLiquidGlass"
        case .liquidGlassDark: return "AppIconPreviewLiquidGlassDark"
        case .liquidGlassClear: return "AppIconPreviewLiquidGlassClear"
        case .liquidGlassClearDark: return "AppIconPreviewLiquidGlassClearDark"
        case .neonSilver: return "AppIconPreviewNeonSilver"
        case .neonCyan: return "AppIconPreviewNeonCyan"
        case .neonViolet: return "AppIconPreviewNeonViolet"
        }
    }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .monochrome: return "Monochrome"
        case .liquidGlass: return "Liquid Glass"
        case .liquidGlassDark: return "Liquid Glass Dark"
        case .liquidGlassClear: return "Liquid Glass Clear"
        case .liquidGlassClearDark: return "Liquid Glass Clear Dark"
        case .neonSilver: return "Neon Silver"
        case .neonCyan: return "Neon Cyan"
        case .neonViolet: return "Neon Violet"
        }
    }

    public static func fromAlternateIconName(_ name: String?) -> AppIconOption {
        guard let name, !name.isEmpty else { return .default }
        return AppIconOption(rawValue: name) ?? .default
    }
}
