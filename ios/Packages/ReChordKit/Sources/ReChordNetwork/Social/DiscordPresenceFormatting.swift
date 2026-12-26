// ReChordNetwork — Discord Rich Presence enums, text/timestamp formatting, audio quality & output device lines.
// Aligned 1:1 with Android DiscordRPC.kt, DiscordAudioQuality.kt & DiscordLoginScreen.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

// MARK: - Discord Enums

/// Online status dot shown on the Discord avatar.
public enum DiscordPresenceStatus: String, CaseIterable, Sendable, Equatable, Identifiable {
    case online
    case idle
    case dnd

    public var id: String { rawValue }

    public static func fromStored(_ raw: String?) -> DiscordPresenceStatus {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let match = Self(rawValue: normalized) else {
            return .online
        }
        return match
    }

    public var labelLocalizationKey: String {
        switch self {
        case .online: return "status_online"
        case .idle: return "status_idle"
        case .dnd: return "status_dnd"
        }
    }

    public var detailLocalizationKey: String {
        switch self {
        case .online: return "status_online_detail"
        case .idle: return "status_idle_detail"
        case .dnd: return "status_dnd_detail"
        }
    }

    public var fallbackLabel: String {
        switch self {
        case .online: return "Online"
        case .idle: return "Idle"
        case .dnd: return "Do not disturb"
        }
    }

    public var fallbackDetail: String {
        switch self {
        case .online: return "Green dot"
        case .idle: return "Amber crescent — as if away"
        case .dnd: return "Red dash — suppresses notifications too"
        }
    }
}

/// Activity verb shown above the Discord Rich Presence card.
public enum DiscordActivityKind: String, CaseIterable, Sendable, Equatable, Identifiable {
    case listening
    case playing
    case watching
    case competing

    public var id: String { rawValue }

    public static func fromStored(_ raw: String?) -> DiscordActivityKind {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let match = Self(rawValue: normalized) else {
            return .listening
        }
        return match
    }

    /// Discord Gateway activity type integer (0 = Playing, 2 = Listening, 3 = Watching, 5 = Competing).
    public var gatewayTypeCode: Int {
        switch self {
        case .playing: return 0
        case .listening: return 2
        case .watching: return 3
        case .competing: return 5
        }
    }

    public var labelLocalizationKey: String {
        switch self {
        case .listening: return "activity_listening"
        case .playing: return "activity_playing"
        case .watching: return "activity_watching"
        case .competing: return "activity_competing"
        }
    }

    public var verbLocalizationKey: String {
        switch self {
        case .listening: return "verb_listening"
        case .playing: return "verb_playing"
        case .watching: return "verb_watching"
        case .competing: return "verb_competing"
        }
    }

    public var fallbackLabel: String {
        switch self {
        case .listening: return "Listening"
        case .playing: return "Playing"
        case .watching: return "Watching"
        case .competing: return "Competing"
        }
    }

    public var fallbackVerb: String {
        switch self {
        case .listening: return "Listening to"
        case .playing: return "Playing"
        case .watching: return "Watching"
        case .competing: return "Competing in"
        }
    }
}

/// Online catalog used to look up HTTPS album covers for local, SMB, WebDAV, Jellyfin, or downloaded tracks.
public enum DiscordArtworkSource: String, CaseIterable, Sendable, Equatable, Identifiable {
    case auto = "auto"
    case appleMusic = "apple_music"
    case deezer = "deezer"
    case youtubeMusic = "youtube_music"
    case off = "off"

    public var id: String { rawValue }

    public static func fromStored(_ raw: String?) -> DiscordArtworkSource {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "apple_music", "apple": return .appleMusic
        case "deezer": return .deezer
        case "youtube_music", "youtube": return .youtubeMusic
        case "off": return .off
        default: return .auto
        }
    }

    public var labelLocalizationKey: String {
        switch self {
        case .auto: return "discord_artwork_source_auto"
        case .appleMusic: return "discord_artwork_source_apple_music"
        case .deezer: return "discord_artwork_source_deezer"
        case .youtubeMusic: return "discord_artwork_source_youtube_music"
        case .off: return "off"
        }
    }

    public var detailLocalizationKey: String {
        switch self {
        case .auto: return "discord_artwork_source_auto_detail"
        case .appleMusic: return "discord_artwork_source_apple_music_detail"
        case .deezer: return "discord_artwork_source_deezer_detail"
        case .youtubeMusic: return "discord_artwork_source_youtube_music_detail"
        case .off: return "discord_artwork_source_off_detail"
        }
    }

    public var fallbackLabel: String {
        switch self {
        case .auto: return "Auto"
        case .appleMusic: return "Apple Music"
        case .deezer: return "Deezer"
        case .youtubeMusic: return "YouTube Music"
        case .off: return "Off"
        }
    }

    public var fallbackDetail: String {
        switch self {
        case .auto: return "Try Apple Music, then Deezer, then YouTube Music"
        case .appleMusic: return "Look up covers in Apple Music"
        case .deezer: return "Look up covers in Deezer"
        case .youtubeMusic: return "Look up covers in YouTube Music"
        case .off: return "Show the ReChord icon instead of looking up covers"
        }
    }
}

// MARK: - Discord RPC Formatting, Validation & Audio Quality Helpers

public enum DiscordRPCFormatter: Sendable {
    public static let projectURL = "https://github.com/dabestakoh/ReChord"
    public static let defaultAppName = "ReChord"
    public static let defaultButton1 = "Listen on YouTube Music"
    public static let defaultButton2 = "Visit ReChord"
    public static let textLimit = 128
    public static let buttonLimit = 32
    public static let maxDeviceNameChars = 28

    private static let genericUSBNames: Set<String> = [
        "system default", "usb", "usb audio", "usb dac", "usb headset", "usb device",
    ]
    private static let genericBluetoothNames: Set<String> = [
        "system default", "bluetooth", "bluetooth audio", "bt",
    ]

    /// Returns true if `videoId` is a standard 11-character YouTube video ID.
    public static func isYouTubeVideoId(_ videoId: String) -> Bool {
        guard videoId.count == 11 else { return false }
        for scalar in videoId.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            if !isAlphaNum && v != 45 && v != 95 { // '-' or '_'
                return false
            }
        }
        return true
    }

    public static func watchURL(for song: Song) -> String? {
        guard isYouTubeVideoId(song.videoId) else { return nil }
        return "https://music.youtube.com/watch?v=\(song.videoId)"
    }

    /// Resolves `{song_name}`, `{artist_name}`, and `{album_name}` template variables (Android `DiscordRPC.resolveVariables` parity).
    public static func resolveVariables(_ text: String, song: Song) -> String {
        text
            .replacingOccurrences(of: "{song_name}", with: song.title)
            .replacingOccurrences(of: "{artist_name}", with: song.artist)
            .replacingOccurrences(of: "{album_name}", with: song.albumName ?? "")
    }

    public static func sanitizeActivityName(_ raw: String, fallback: String = defaultAppName) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallback : trimmed
        let clamped = String(candidate.prefix(textLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clamped.isEmpty ? String(fallback.prefix(textLimit)) : clamped
    }

    /// Discord requires `details`, `state`, and `large_text` to be 2..128 chars when present;
    /// pads 1-char strings with a zero-width space (`\u{200B}`) to match Android `DiscordRPC.sanitizePresenceField`.
    public static func sanitizePresenceField(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let clamped = String(trimmed.prefix(textLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        if clamped.isEmpty { return nil }
        if clamped.count == 1 { return "\(clamped)\u{200B}" }
        return clamped
    }

    public static func sanitizeButtonLabel(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallback : trimmed
        let clamped = String(candidate.prefix(buttonLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clamped.isEmpty ? String(fallback.prefix(buttonLimit)) : clamped
    }

    /// Formats title with playback speed suffix (e.g., `"Song [1.25x]"`) when speed deviates from 1.0x.
    public static func titleWithPlaybackRate(_ title: String, playbackSpeed: Float) -> String {
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? playbackSpeed : 1.0
        guard abs(safeSpeed - 1.0) >= 0.005 else { return title }
        return "\(title) [\(String(format: "%.2fx", locale: Locale(identifier: "en_US_POSIX"), safeSpeed))]"
    }

    /// Computes Discord epoch-millisecond start/end timestamps adjusted for `playbackSpeed`.
    public static func computeTimestamps(
        nowMs: Int64,
        positionMs: Int64,
        durationMs: Int64,
        songDurationMs: Int64,
        playbackSpeed: Float
    ) -> (startMs: Int64, endMs: Int64?) {
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? Double(playbackSpeed) : 1.0
        let effectiveDuration: Int64 = durationMs > 0 ? durationMs : (songDurationMs > 0 ? songDurationMs : 0)
        let safePosition: Int64 = effectiveDuration > 0
            ? min(max(0, positionMs), effectiveDuration)
            : max(0, positionMs)
        let startDelta = Int64(Double(safePosition) / safeSpeed)
        let startMs = nowMs - startDelta
        let endMs: Int64? = effectiveDuration > 0
            ? nowMs + Int64(Double(effectiveDuration - safePosition) / safeSpeed)
            : nil
        return (startMs, endMs)
    }

    /// Normalizes YouTube `vi_webp` URLs to JPEG so Discord's media proxy accepts them reliably.
    public static func normalizeArtworkURL(_ urlString: String) -> String {
        let pattern = #"^https?://i\d*\.ytimg\.com/vi_webp/([A-Za-z0-9_-]{11})/[^?]+(?:\?.*)?$"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
           match.numberOfRanges >= 2,
           let idRange = Range(match.range(at: 1), in: urlString) {
            return "https://i.ytimg.com/vi/\(urlString[idRange])/hqdefault.jpg"
        }
        return urlString
    }

    /// Rejects loopback, private LAN, and link-local HTTP URLs (such as local WebDAV/Jellyfin servers)
    /// that Discord's cloud proxy cannot fetch and should never learn about.
    public static func isPublicHTTPURL(_ urlString: String?) -> Bool {
        guard let urlString, !urlString.isEmpty else { return false }
        let lower = urlString.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://"),
              let url = URL(string: urlString),
              let rawHost = url.host?.lowercased() else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return false }
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host == "::1"
            || host == "0:0:0:0:0:0:0:1" {
            return false
        }
        if host.contains(":") {
            let firstSegment = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            guard let firstHextet = UInt16(firstSegment, radix: 16) else { return false }
            if (0xFE80...0xFEBF).contains(firstHextet)
                || (0xFC00...0xFDFF).contains(firstHextet)
                || firstHextet == 0 {
                return false
            }
            return true
        }
        let parts = host.split(separator: ".")
        if parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]), let d = Int(parts[3]),
           parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            guard (0...255).contains(a), (0...255).contains(b), (0...255).contains(c), (0...255).contains(d) else {
                return false
            }
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
            return true
        }
        return host.contains(".")
    }

    // MARK: - Legacy Token Shape Check (Android DiscordLoginScreen.kt Parity)

    public static func normalizeLegacyToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Validates basic Discord user-token shape (three dot-separated segments or `mfa.<payload>`, >= 50 chars, no whitespace).
    public static func isLegacyTokenShape(_ raw: String) -> Bool {
        let clean = normalizeLegacyToken(raw)
        guard clean.count >= 50, clean.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return false
        }
        if clean.hasPrefix("mfa.") {
            let suffix = clean.dropFirst(4)
            return !suffix.isEmpty && !suffix.contains(".")
        }
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty }
    }

    // MARK: - Avatar URL Builder

    public static func avatarURL(userId: String, avatarHash: String?) -> URL? {
        let trimmedHash = avatarHash?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedHash.hasPrefix("https://") {
            return URL(string: trimmedHash)
        }
        let trimmedId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty, !trimmedHash.isEmpty else { return nil }
        let ext = trimmedHash.hasPrefix("a_") ? "gif" : "png"
        return URL(string: "https://cdn.discordapp.com/avatars/\(trimmedId)/\(trimmedHash).\(ext)?size=128")
    }

    // MARK: - Audio Quality & Output Device Line (Android DiscordAudioQuality.kt Parity)

    /// Compact premium audio quality tag (`◗◖ Dolby Atmos`, `Hi-Res`, `Lossless`), or `nil` for lossy streams.
    public static func audioQualityLine(format: PlaybackAudioFormat) -> String? {
        if format.isDolbyAtmos {
            let channels = nonStereoChannelLabel(format.channelCount)
            let codec = cleanCodecLabel(format.codecName)
            var parts = ["◗◖ Dolby Atmos"]
            if let channels {
                parts.append(channels)
            } else if let codec {
                parts.append(codec)
            }
            return String(parts.joined(separator: " · ").prefix(textLimit)).trimmingCharacters(in: .whitespaces)
        }

        let isHiRes = format.isDSD
            || (format.isLossless && ((format.sourceSampleRateHz ?? 0) > 48_000 || (format.sourceBitDepth ?? 0) > 16))
        let quality: String
        if isHiRes {
            quality = "Hi-Res"
        } else if format.isLossless {
            quality = "Lossless"
        } else {
            return nil
        }

        let codec = cleanCodecLabel(format.codecName)
        let ratePart: String? = {
            if let rate = format.sourceSampleRateHz, rate > 0 {
                if format.isDSD && rate >= 1_000_000 {
                    let mhz = Double(rate) / 1_000_000.0
                    return String(format: "%.1fMHz", locale: Locale(identifier: "en_US_POSIX"), mhz)
                }
                let khz = formatCompactKilohertz(rate)
                if let depth = format.sourceBitDepth, depth > 0 {
                    return "\(depth)/\(khz)"
                }
                return khz
            }
            if let depth = format.sourceBitDepth, depth > 0 {
                return "\(depth)-bit"
            }
            return nil
        }()
        let codecAndRate = [codec, ratePart].compactMap { $0 }.joined(separator: " ")
        var parts = [quality]
        if !codecAndRate.isEmpty {
            parts.append(codecAndRate)
        }
        if let nonStereo = nonStereoChannelLabel(format.channelCount) {
            parts.append(nonStereo)
        }
        return String(parts.joined(separator: " · ").prefix(textLimit)).trimmingCharacters(in: .whitespaces)
    }

    /// Compact label for an active USB DAC or Bluetooth output device, or `nil` on speaker/wired/HDMI.
    public static func outputDeviceLabel(format: PlaybackAudioFormat) -> String? {
        switch format.routeKind {
        case .usbDAC:
            if let name = sanitizeOutputDeviceName(format.outputPortName, genericNames: genericUSBNames) {
                return "USB DAC: \(name)"
            }
            return "USB DAC"
        case .bluetooth:
            if let name = sanitizeOutputDeviceName(format.outputPortName, genericNames: genericBluetoothNames) {
                return "BT: \(name)"
            }
            return "Bluetooth"
        default:
            return nil
        }
    }

    /// Combines optional audio quality line and active USB/Bluetooth device label into `assets.large_text`.
    public static func presenceBottomLine(
        format: PlaybackAudioFormat?,
        showAudioQuality: Bool,
        showOutputDevice: Bool
    ) -> String? {
        guard let format else { return nil }
        let quality = showAudioQuality ? audioQualityLine(format: format) : nil
        let device = showOutputDevice ? outputDeviceLabel(format: format) : nil
        if let quality, let device {
            let combined = "\(quality) · \(device)"
            return combined.count <= textLimit ? combined : quality
        }
        guard let single = quality ?? device, !single.isEmpty else { return nil }
        return String(single.prefix(textLimit)).trimmingCharacters(in: .whitespaces)
    }

    private static func cleanCodecLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.uppercased()
    }

    private static func formatCompactKilohertz(_ rateHz: Int) -> String {
        let formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(rateHz) / 1000.0)
        if formatted.hasSuffix(".0") {
            return String(formatted.dropLast(2)) + "k"
        }
        return formatted + "k"
    }

    private static func nonStereoChannelLabel(_ channels: Int) -> String? {
        if channels <= 0 || channels == 2 { return nil }
        if channels == 1 { return "Mono" }
        return "\(channels) ch"
    }

    private static func sanitizeOutputDeviceName(_ raw: String, genericNames: Set<String>) -> String? {
        let collapsed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty, !genericNames.contains(collapsed.lowercased()) else { return nil }
        if collapsed.count > maxDeviceNameChars {
            return String(collapsed.prefix(maxDeviceNameChars - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return collapsed
    }
}
