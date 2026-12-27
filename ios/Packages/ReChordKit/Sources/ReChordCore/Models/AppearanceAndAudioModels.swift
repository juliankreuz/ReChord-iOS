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

/// Speaker driver cone surface textures matching upstream ReChord `SpeakerConeFinish`.
public enum SpeakerConeFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case paper
    case woven
    case aluminum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paper: return "Paper"
        case .woven: return "Woven"
        case .aluminum: return "Brushed aluminum"
        }
    }

    public static func fromStored(_ raw: String?) -> SpeakerConeFinish? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        if let direct = SpeakerConeFinish(rawValue: key) { return direct }
        switch key {
        case "paper": return .paper
        case "woven": return .woven
        case "aluminum", "aluminium", "brushed_aluminum": return .aluminum
        default: return nil
        }
    }
}

/// Speaker chassis & cone color modes matching upstream ReChord `SpeakerColorMode`.
public enum SpeakerColorMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case graphite
    case album
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .graphite: return "Graphite"
        case .album: return "Match album art"
        case .custom: return "Custom"
        }
    }

    public static func fromStored(_ raw: String?) -> SpeakerColorMode? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        return SpeakerColorMode(rawValue: key)
    }
}

/// Vinyl record color source matching Android `VinylColorMode`.
public enum VinylColorMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case black
    case album
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .black: return "Black"
        case .album: return "Match album art"
        case .custom: return "Custom"
        }
    }

    public var androidRawValue: String {
        rawValue.uppercased()
    }

    public static func fromStored(_ raw: String?) -> VinylColorMode? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        return VinylColorMode(rawValue: key)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = VinylColorMode.fromStored(raw) ?? .black
    }
}

/// Vinyl record surface & pressing finishes (16 procedural finishes matching ReChord Android `VinylFinish`).
public enum VinylFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case plain
    case translucent
    case smoked
    case marbled
    case swirl
    case galaxy
    case splatter
    case split
    case colorInColor
    case shimmer
    case metallic
    case glitter
    case pictureDisc
    case pinwheel
    case triColor
    case goldRecord

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .plain: return "Plain"
        case .translucent: return "Translucent"
        case .smoked: return "Smoked"
        case .marbled: return "Marbled"
        case .swirl: return "Swirl"
        case .galaxy: return "Galaxy"
        case .splatter: return "Splatter"
        case .split: return "Split"
        case .colorInColor: return "Color-in-color"
        case .shimmer: return "Shimmer"
        case .metallic: return "Metallic"
        case .glitter: return "Glitter"
        case .pictureDisc: return "Picture disc"
        case .pinwheel: return "Pinwheel"
        case .triColor: return "Tri-Color"
        case .goldRecord: return "Gold Record"
        }
    }

    public var l10nKey: String {
        switch self {
        case .plain: return "vinyl_finish_plain"
        case .translucent: return "vinyl_finish_translucent"
        case .smoked: return "vinyl_finish_smoked"
        case .marbled: return "vinyl_finish_marbled"
        case .swirl: return "vinyl_finish_swirl"
        case .galaxy: return "vinyl_finish_galaxy"
        case .splatter: return "vinyl_finish_splatter"
        case .split: return "vinyl_finish_split"
        case .colorInColor: return "vinyl_finish_color_in_color"
        case .shimmer: return "vinyl_finish_shimmer"
        case .metallic: return "vinyl_finish_metallic"
        case .glitter: return "vinyl_finish_glitter"
        case .pictureDisc: return "vinyl_finish_picture_disc"
        case .pinwheel: return "vinyl_finish_pinwheel"
        case .triColor: return "vinyl_finish_tri_color"
        case .goldRecord: return "vinyl_finish_gold"
        }
    }

    public var androidRawValue: String {
        switch self {
        case .plain: return "PLAIN"
        case .translucent: return "TRANSLUCENT"
        case .smoked: return "SMOKED"
        case .marbled: return "MARBLED"
        case .swirl: return "SWIRL"
        case .galaxy: return "GALAXY"
        case .splatter: return "SPLATTER"
        case .split: return "SPLIT"
        case .colorInColor: return "COLOR_IN_COLOR"
        case .shimmer: return "SHIMMER"
        case .metallic: return "METALLIC"
        case .glitter: return "GLITTER"
        case .pictureDisc: return "PICTURE_DISC"
        case .pinwheel: return "PINWHEEL"
        case .triColor: return "TRI_COLOR"
        case .goldRecord: return "GOLD_RECORD"
        }
    }

    /// True when the Record color mode applies to this finish (false for Picture disc and Gold Record).
    public var isColorEditable: Bool {
        self != .pictureDisc && self != .goldRecord
    }

    /// True when this finish accepts a secondary / accent color override in Custom mode.
    public var usesAccentColor: Bool {
        isColorEditable && self != .plain && self != .translucent
    }

    /// Lossless decoder supporting Android enum names, current iOS rawValues, and legacy color-named iOS presets.
    public static func fromStored(_ raw: String?) -> VinylFinish? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let direct = VinylFinish(rawValue: trimmed) { return direct }
        switch trimmed.lowercased() {
        case "plain", "classicblack", "classic_black", "pearlwhite", "crimsonruby", "cobaltblue",
             "emeraldjade", "amberhoney", "rosequartz", "violethaze", "artworkmatched":
            return .plain
        case "translucent", "frostedice":
            return .translucent
        case "smoked", "smokedclear", "smoked_clear":
            return .smoked
        case "marbled":
            return .marbled
        case "swirl":
            return .swirl
        case "galaxy":
            return .galaxy
        case "splatter", "midnightsplatter", "midnight_splatter":
            return .splatter
        case "split":
            return .split
        case "colorincolor", "color_in_color":
            return .colorInColor
        case "shimmer":
            return .shimmer
        case "metallic", "silverchrome", "copperbronze":
            return .metallic
        case "glitter":
            return .glitter
        case "picturedisc", "picture_disc":
            return .pictureDisc
        case "pinwheel":
            return .pinwheel
        case "tricolor", "tri_color":
            return .triColor
        case "goldrecord", "gold_record", "goldmetallic", "obsidiangold":
            return .goldRecord
        default:
            return nil
        }
    }

    /// Migrates legacy color-named iOS finishes into an equivalent `(finish, colorMode, customHex)` triple.
    public static func migrateLegacyPreset(_ raw: String?) -> (finish: VinylFinish, colorMode: VinylColorMode?, customHex: String?)? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        switch key {
        case "classicblack": return (.plain, .black, nil)
        case "obsidiangold": return (.goldRecord, nil, nil)
        case "pearlwhite": return (.plain, .custom, "E3D8BE")
        case "crimsonruby": return (.plain, .custom, "C53C54")
        case "cobaltblue": return (.plain, .custom, "33668D")
        case "emeraldjade": return (.plain, .custom, "278170")
        case "amberhoney": return (.plain, .custom, "D39433")
        case "smokedclear": return (.smoked, .black, nil)
        case "frostedice": return (.translucent, .custom, "E3D8BE")
        case "rosequartz": return (.plain, .custom, "E05A72")
        case "violethaze": return (.plain, .custom, "704D99")
        case "midnightsplatter": return (.splatter, .black, nil)
        case "goldmetallic": return (.goldRecord, nil, nil)
        case "silverchrome": return (.metallic, .custom, "E3D8BE")
        case "copperbronze": return (.metallic, .custom, "D39433")
        case "artworkmatched": return (.plain, .album, nil)
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = VinylFinish.fromStored(raw) ?? .plain
    }
}

/// Tape Deck Studio reel finishes (5 finishes matching ReChord Android `ReelFinish`).
public enum TapeDeckFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case aluminum
    case black
    case gold
    case chrome
    case smoked

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aluminum: return "Brushed aluminum"
        case .black: return "Black anodized"
        case .gold: return "Champagne gold"
        case .chrome: return "Polished chrome"
        case .smoked: return "Smoked clear"
        }
    }

    public var l10nKey: String {
        switch self {
        case .aluminum: return "tape_deck_finish_aluminum"
        case .black: return "tape_deck_finish_black"
        case .gold: return "tape_deck_finish_gold"
        case .chrome: return "tape_deck_finish_chrome"
        case .smoked: return "tape_deck_finish_smoked"
        }
    }

    public var androidRawValue: String {
        rawValue.uppercased()
    }

    /// Lossless decoder supporting Android enum names, current iOS rawValues, and legacy iOS names.
    public static func fromStored(_ raw: String?) -> TapeDeckFinish? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        if let direct = TapeDeckFinish(rawValue: key) { return direct }
        switch key {
        case "brushedsilver", "brushed_silver", "aluminium": return .aluminum
        case "mattegraphite", "matte_graphite", "midnightanodized", "midnight_anodized": return .black
        case "champagnegold", "champagne_gold": return .gold
        case "rawtitanium", "raw_titanium", "polishedchrome", "polished_chrome": return .chrome
        case "smokedclear", "smoked_clear": return .smoked
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TapeDeckFinish.fromStored(raw) ?? .aluminum
    }
}

/// Tape Deck album cover placement on the supply reel matching Android `ReelCover`.
public enum TapeReelCover: String, Codable, Sendable, CaseIterable, Identifiable {
    case center
    case wholeReel
    case full

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .center: return "Center"
        case .wholeReel: return "Whole reel"
        case .full: return "Full cover"
        }
    }

    public var l10nKey: String {
        switch self {
        case .center: return "tape_deck_cover_center"
        case .wholeReel: return "tape_deck_cover_whole_reel"
        case .full: return "tape_deck_cover_full"
        }
    }

    public var androidRawValue: String {
        switch self {
        case .center: return "CENTER"
        case .wholeReel: return "WHOLE_REEL"
        case .full: return "FULL"
        }
    }

    public static func fromStored(_ raw: String?) -> TapeReelCover? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        switch key {
        case "center": return .center
        case "wholereel", "whole_reel": return .wholeReel
        case "full": return .full
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TapeReelCover.fromStored(raw) ?? .center
    }
}

/// Tape Deck reel color mode matching Android `ReelColorMode`.
public enum TapeReelColorMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case natural
    case album
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .natural: return "Natural"
        case .album: return "Match album art"
        case .custom: return "Custom"
        }
    }

    public var androidRawValue: String {
        rawValue.uppercased()
    }

    public static func fromStored(_ raw: String?) -> TapeReelColorMode? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        return TapeReelColorMode(rawValue: key)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TapeReelColorMode.fromStored(raw) ?? .natural
    }
}

/// Magnetic oxide tape color matching Android `TapeColor`.
public enum TapeColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case brown
    case black

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brown: return "Classic brown"
        case .black: return "Jet black"
        }
    }

    public var l10nKey: String {
        switch self {
        case .brown: return "tape_deck_tape_brown"
        case .black: return "tape_deck_tape_black"
        }
    }

    public var androidRawValue: String {
        rawValue.uppercased()
    }

    public static func fromStored(_ raw: String?) -> TapeColor? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        return TapeColor(rawValue: key)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TapeColor.fromStored(raw) ?? .brown
    }
}

/// Default Now Playing backdrop theme matching Android `PlayerTheme`.
public enum PlayerTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case legacy
    case simple

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .legacy: return "Legacy"
        case .simple: return "Simple"
        }
    }

    public var l10nKey: String {
        switch self {
        case .default: return "player_theme_default"
        case .legacy: return "player_theme_legacy"
        case .simple: return "player_theme_simple"
        }
    }

    public var subtitleL10nKey: String {
        switch self {
        case .default: return "player_theme_default_subtitle"
        case .legacy: return "player_theme_legacy_subtitle"
        case .simple: return "player_theme_simple_subtitle"
        }
    }

    public var subtitleFallback: String {
        switch self {
        case .default: return "Deep, vibrant colors pulled directly from the album art"
        case .legacy: return "Softer mesh gradient from the original player"
        case .simple: return "Plain dark background with no artwork tint"
        }
    }

    public var androidRawValue: String {
        rawValue.uppercased()
    }

    public static func fromStored(_ raw: String?) -> PlayerTheme? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else {
            return nil
        }
        return PlayerTheme(rawValue: key)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = PlayerTheme.fromStored(raw) ?? .default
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

    /// Returns `true` when Now Playing should show `"Upgrading quality"` — either during an
    /// active seamless lossless upgrade or while resolving/buffering a remote track before its
    /// live audio format has been measured. Local disk files and mid-track scrubs never flash it.
    public static func shouldShowUpgradingBadge(
        isUpgradingQuality: Bool,
        isBuffering: Bool,
        hasConfirmedFormat: Bool,
        isLocalTrack: Bool
    ) -> Bool {
        if isUpgradingQuality { return true }
        guard !isLocalTrack, isBuffering else { return false }
        return !hasConfirmedFormat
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
