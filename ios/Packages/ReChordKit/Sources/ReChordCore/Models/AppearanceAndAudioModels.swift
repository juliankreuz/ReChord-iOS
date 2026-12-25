import Foundation

/// Playback repeat modes.
public enum RepeatMode: String, Codable, Sendable, CaseIterable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// The 5 Now Playing skins supported across ReChord.
public enum NowPlayingSkin: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case vinyl
    case poster
    case tapeDeck
    case speaker

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .vinyl: return "Vinyl"
        case .poster: return "Poster"
        case .tapeDeck: return "Tape Deck"
        case .speaker: return "Speaker"
        }
    }

    /// True for deck-style skins built on the turntable/deck frame (Vinyl, Tape Deck, Speaker).
    public var isDeck: Bool {
        self == .vinyl || self == .tapeDeck || self == .speaker
    }

    /// True for deck skins that stay put on swipe and run an in-place track change animation.
    public var holdsStillOnSwipe: Bool {
        self == .tapeDeck || self == .speaker
    }
}

/// Speaker driver cone surface textures matching upstream ReChord v1.31.0 `SpeakerConeFinish`.
public enum SpeakerConeFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case paper
    case woven
    case aluminum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paper: return "Paper"
        case .woven: return "Woven"
        case .aluminum: return "Aluminum"
        }
    }
}

/// Speaker chassis & cone color modes matching upstream ReChord v1.31.0 `SpeakerColorMode`.
public enum SpeakerColorMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case graphite
    case album
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .graphite: return "Graphite"
        case .album: return "Album"
        case .custom: return "Custom"
        }
    }
}

/// Vinyl Studio finishes (16 finishes matching ReChord Android).
public enum VinylFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case classicBlack
    case obsidianGold
    case pearlWhite
    case crimsonRuby
    case cobaltBlue
    case emeraldJade
    case amberHoney
    case smokedClear
    case frostedIce
    case roseQuartz
    case violetHaze
    case midnightSplatter
    case goldMetallic
    case silverChrome
    case copperBronze
    case artworkMatched
    case pictureDisc

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classicBlack: return "Classic Black"
        case .obsidianGold: return "Obsidian Gold"
        case .pearlWhite: return "Pearl White"
        case .crimsonRuby: return "Crimson Ruby"
        case .cobaltBlue: return "Cobalt Blue"
        case .emeraldJade: return "Emerald Jade"
        case .amberHoney: return "Amber Honey"
        case .smokedClear: return "Smoked Clear"
        case .frostedIce: return "Frosted Ice"
        case .roseQuartz: return "Rose Quartz"
        case .violetHaze: return "Violet Haze"
        case .midnightSplatter: return "Midnight Splatter"
        case .goldMetallic: return "Gold Metallic"
        case .silverChrome: return "Silver Chrome"
        case .copperBronze: return "Copper Bronze"
        case .artworkMatched: return "Artwork Matched"
        case .pictureDisc: return "Picture Disc"
        }
    }
}

/// Tape Deck Studio metallic finishes (5 finishes matching ReChord Android).
public enum TapeDeckFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case brushedSilver
    case matteGraphite
    case champagneGold
    case midnightAnodized
    case rawTitanium

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brushedSilver: return "Brushed Silver"
        case .matteGraphite: return "Matte Graphite"
        case .champagneGold: return "Champagne Gold"
        case .midnightAnodized: return "Midnight Anodized"
        case .rawTitanium: return "Raw Titanium"
        }
    }
}

/// Expressive synced lyrics animation styles.
public enum LyricsStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case motion
    case wave
    case lift
    case plain

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .motion: return "Motion"
        case .wave: return "Wave"
        case .lift: return "Lift"
        case .plain: return "Plain"
        }
    }
}

/// Active iOS audio route category.
public enum AudioRouteKind: String, Codable, Sendable, Hashable {
    case speaker
    case wiredHeadphones
    case usbDAC
    case bluetooth
    case airPlay
    case hdmi
    case carAudio
    case unknown

    public var displayName: String {
        switch self {
        case .speaker: return "Built-In Speaker"
        case .wiredHeadphones: return "Wired Headphones"
        case .usbDAC: return "USB Audio DAC"
        case .bluetooth: return "Bluetooth Wireless"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .unknown: return "Audio Output"
        }
    }

    /// True when CoreAudio can switch this output's hardware sample-rate clock natively (USB UAC2, wired, HDMI).
    /// Fixed-clock routes (built-in speaker, Bluetooth, AirPlay, CarPlay) always run at their fixed clock and
    /// must never undergo audio-session deactivation cycles for native sample-rate matching.
    public var supportsNativeClockSwitching: Bool {
        switch self {
        case .usbDAC, .wiredHeadphones, .hdmi:
            return true
        case .speaker, .bluetooth, .airPlay, .carAudio, .unknown:
            return false
        }
    }
}

/// User-facing audio quality tier aligned with Android `LosslessOrStats` / `NerdStats.kt`.
public enum AudioQualityTier: String, Sendable, Equatable {
    case upgrading
    case hiResLossless
    case lossless
    case dolbyAtmos
    case highQuality
    case none
}

/// Physical device class used for user-facing built-in audio output labels (`"This iPhone"` / `"This iPad"`).
public enum DeviceFormFactor: String, Sendable, Equatable {
    case phone
    case pad
    case mac
}

/// Pure, platform-neutral formatter for audio output device labels and Audio Pipeline summaries.
public enum AudioOutputLabelFormatter {
    /// Returns the built-in device speaker label for the current form factor when no localized override is supplied.
    public static func defaultBuiltInLabel(
        for formFactor: DeviceFormFactor,
        phoneLabel: String = "This iPhone",
        padLabel: String = "This iPad",
        macLabel: String = "This Mac"
    ) -> String {
        switch formFactor {
        case .phone: return phoneLabel
        case .pad: return padLabel
        case .mac: return macLabel
        }
    }

    /// Resolves what to display for an active audio route, replacing generic iOS built-in port names
    /// (`"Speaker"`, `"Receiver"`, `"iPhone Speaker"`, etc.) with `"This iPhone"` or `"This iPad"`.
    public static func displayName(
        routeKind: AudioRouteKind,
        rawPortName: String,
        formFactor: DeviceFormFactor,
        phoneLabel: String = "This iPhone",
        padLabel: String = "This iPad",
        macLabel: String = "This Mac",
        wiredLabel: String = "Wired headphones",
        usbFallbackLabel: String = "USB Audio",
        hdmiLabel: String = "HDMI"
    ) -> String {
        let trimmed = rawPortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let isGenericBuiltIn = trimmed.isEmpty
            || lower == "speaker"
            || lower == "receiver"
            || lower == "built-in speaker"
            || lower == "built-in receiver"
            || lower == "iphone speaker"
            || lower == "ipad speaker"
            || lower == "iphone"
            || lower == "ipad"
            || lower == "this phone"

        switch routeKind {
        case .speaker:
            return defaultBuiltInLabel(
                for: formFactor,
                phoneLabel: phoneLabel,
                padLabel: padLabel,
                macLabel: macLabel
            )
        case .wiredHeadphones:
            if isGenericBuiltIn || lower == "headphones" || lower == "wired headphones" || lower == "line out" {
                return wiredLabel
            }
            return trimmed
        case .usbDAC:
            return (trimmed.isEmpty || isGenericBuiltIn) ? usbFallbackLabel : trimmed
        case .hdmi:
            return (trimmed.isEmpty || isGenericBuiltIn || lower == "hdmi") ? hdmiLabel : trimmed
        case .bluetooth, .airPlay, .carAudio:
            return trimmed.isEmpty ? routeKind.displayName : trimmed
        case .unknown:
            return isGenericBuiltIn
                ? defaultBuiltInLabel(for: formFactor, phoneLabel: phoneLabel, padLabel: padLabel, macLabel: macLabel)
                : trimmed
        }
    }

    /// Concise negotiated output summary shown in the Audio Output flyout's Audio Pipeline row.
    public static func pipelineRowSummary(for format: PlaybackAudioFormat) -> String {
        var parts: [String] = []
        if let codec = format.codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            parts.append(codec.uppercased())
        }
        if format.isLossless, let bits = format.sourceBitDepth, bits > 0 {
            parts.append("\(bits)-bit")
        }
        if let rate = format.outputSampleRateHz ?? format.sourceSampleRateHz, rate > 0 {
            parts.append(AudioFidelity.formatRate(rate))
        }
        if parts.isEmpty {
            return format.routeKind.displayName
        }
        return parts.joined(separator: " · ")
    }
}

/// Snapshot of the currently negotiated audio pipeline format.
public struct PlaybackAudioFormat: Sendable, Equatable {
    public let codecName: String?
    public let sourceSampleRateHz: Int?
    public let outputSampleRateHz: Int?
    public let sourceBitDepth: Int?
    public let outputBitDepth: Int?
    public let bitrateKbps: Int?
    public let channelCount: Int
    public let routeKind: AudioRouteKind
    public let outputPortName: String
    public let systemOutputVolume: Float
    public let isDSD: Bool
    public let isDoPActive: Bool
    public let isDolbyAtmos: Bool

    public static let empty = PlaybackAudioFormat()

    public init(
        codecName: String? = nil,
        sourceSampleRateHz: Int? = nil,
        outputSampleRateHz: Int? = nil,
        sourceBitDepth: Int? = nil,
        outputBitDepth: Int? = nil,
        bitrateKbps: Int? = nil,
        channelCount: Int = 2,
        routeKind: AudioRouteKind = .speaker,
        outputPortName: String = "Speaker",
        systemOutputVolume: Float = 1.0,
        isDSD: Bool = false,
        isDoPActive: Bool = false,
        isDolbyAtmos: Bool = false
    ) {
        self.codecName = codecName
        self.sourceSampleRateHz = sourceSampleRateHz
        self.outputSampleRateHz = outputSampleRateHz
        self.sourceBitDepth = sourceBitDepth
        self.outputBitDepth = outputBitDepth
        self.bitrateKbps = bitrateKbps
        self.channelCount = channelCount
        self.routeKind = routeKind
        self.outputPortName = outputPortName
        self.systemOutputVolume = systemOutputVolume
        self.isDSD = isDSD
        self.isDoPActive = isDoPActive
        self.isDolbyAtmos = isDolbyAtmos
    }

    public var isLossless: Bool {
        guard let codec = codecName?.lowercased() else { return false }
        if codec.contains("adpcm") { return false }
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd", "dsf", "dff", "ape", "wavpack"].contains {
            codec.contains($0)
        }
    }

    public var isHiRes: Bool {
        guard isLossless else { return false }
        let rate = sourceSampleRateHz ?? 0
        let bits = sourceBitDepth ?? 0
        return rate > 48_000 || bits > 16
    }

    /// True when the active stream is Dolby Atmos / E-AC-3 JOC.
    public var isSpatialDolbyAtmos: Bool {
        if isDolbyAtmos { return true }
        guard let codec = codecName?.lowercased() else { return false }
        return codec.contains("atmos") || codec.contains("ec-3") || codec.contains("eac3") || codec.contains("ac-4")
    }

    /// True for high-bitrate lossy streams (>= 256 kbps), matching Android `NerdStats.isHiQuality`.
    public var isHiQuality: Bool {
        guard !isLossless && !isSpatialDolbyAtmos else { return false }
        return (bitrateKbps ?? 0) >= 256
    }

    /// Resolves the badge tier displayed on all Now Playing layouts (Android `LosslessOrStats` parity).
    public func qualityTier(isUpgrading: Bool = false) -> AudioQualityTier {
        if isUpgrading { return .upgrading }
        if isLossless && isHiRes { return .hiResLossless }
        if isLossless { return .lossless }
        if isSpatialDolbyAtmos { return .dolbyAtmos }
        if isHiQuality { return .highQuality }
        return .none
    }

    /// Concise live format summary for Now Playing pill and Audio Pipeline sheet.
    public var technicalBadgeText: String? {
        guard let codec = codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty else {
            return nil
        }
        var parts: [String] = [codec.uppercased()]
        if isLossless {
            if let bits = sourceBitDepth, bits > 0 {
                parts.append("\(bits)-bit")
            }
            if let rate = sourceSampleRateHz, rate > 0 {
                if rate % 1000 == 0 {
                    parts.append("\(rate / 1000) kHz")
                } else {
                    parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
                }
            }
        } else if let kbps = bitrateKbps, kbps > 0 {
            parts.append("\(kbps) kbps")
        } else if let rate = sourceSampleRateHz, rate > 0 {
            if rate % 1000 == 0 {
                parts.append("\(rate / 1000) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Clean single-line technical stream summary matching Android `NerdStats.Snapshot.describe()`,
    /// omitting unknown placeholders so `"PCM · — / —"` never appears.
    public func nerdStatsSummary(fidelityScore: Int? = nil) -> String? {
        guard let codec = codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty else {
            return nil
        }
        var parts: [String] = [codec.uppercased()]
        if let bits = sourceBitDepth, bits > 0 {
            parts.append("\(bits)-bit")
        }
        if let rate = sourceSampleRateHz, rate > 0 {
            parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
        }
        if let kbps = bitrateKbps, kbps > 0 {
            parts.append("\(kbps) kbps")
        }
        parts.append(channelCount == 1 ? "Mono" : (channelCount > 2 ? "\(channelCount)ch" : "Stereo"))
        let base = parts.joined(separator: " · ")
        if let fidelityScore {
            return "\(base) → \(outputPortName) (\(fidelityScore)/100)"
        }
        return "\(base) → \(outputPortName)"
    }
}
