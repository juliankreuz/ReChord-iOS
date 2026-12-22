// ReChordUI — Localization lookup (20-locale Localizable.xcstrings), hex color parsing, and haptics.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordLibrary
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Resolves localized strings from `App/Localizable.xcstrings` (all 20 ReChord locales)
/// with a deterministic fallback for SwiftPM tests and previews.
public enum ReChordL10n {
    public static func string(_ key: String, fallback: String) -> String {
        let value = Bundle.main.localizedString(forKey: key, value: "__MISSING__", table: nil)
        if value == "__MISSING__" || value == key {
            return fallback
        }
        return value
    }

    public static func format(_ key: String, fallback: String, _ args: CVarArg...) -> String {
        let fmt = string(key, fallback: fallback)
        return String(format: fmt, locale: Locale.current, arguments: args)
    }
}

/// Lightweight haptic feedback helper honoring `AppSettings.hapticFeedback`.
@MainActor
public enum ReChordHaptics {
    public static func tap(enabled: Bool) {
        guard enabled else { return }
        #if os(iOS)
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred(intensity: 0.72)
        #endif
    }

    public static func medium(enabled: Bool) {
        guard enabled else { return }
        #if os(iOS)
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred(intensity: 0.85)
        #endif
    }

    public static func tick(enabled: Bool) {
        guard enabled else { return }
        #if os(iOS)
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
        #endif
    }
}

public extension Color {
    /// Parses `#RRGGBB` or `RRGGBB` hex strings into a SwiftUI `Color`.
    init?(hexString: String?) {
        guard let raw = hexString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

public extension ArtworkTintSample {
    var primary: Color {
        Color(red: primaryRed, green: primaryGreen, blue: primaryBlue)
    }

    var secondary: Color {
        Color(red: secondaryRed, green: secondaryGreen, blue: secondaryBlue)
    }

    var accent: Color {
        Color(red: accentRed, green: accentGreen, blue: accentBlue)
    }

    var deep: Color {
        Color(red: deepRed, green: deepGreen, blue: deepBlue)
    }

    var blob1: Color {
        Color(red: blob1Red, green: blob1Green, blue: blob1Blue)
    }

    var blob2: Color {
        Color(red: blob2Red, green: blob2Green, blue: blob2Blue)
    }

    var blob3: Color {
        Color(red: blob3Red, green: blob3Green, blue: blob3Blue)
    }

    var blob4: Color {
        Color(red: blob4Red, green: blob4Green, blue: blob4Blue)
    }

    var meshBase: Color {
        Color(red: meshBaseRed, green: meshBaseGreen, blue: meshBaseBlue)
    }

    var lyricAccent: Color {
        Color(red: lyricAccentRed, green: lyricAccentGreen, blue: lyricAccentBlue)
    }
}
