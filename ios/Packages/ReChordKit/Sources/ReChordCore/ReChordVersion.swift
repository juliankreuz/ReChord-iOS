// ReChordCore — Centralized app version metadata so backup, User-Agent, and UI stay in sync.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Single source of truth for ReChord's version string across all targets.
public enum ReChordVersion {
    /// Fallback marketing version when running inside SwiftPM unit tests without an app bundle.
    public static let fallbackMarketingVersion = "1.32.3"

    /// Active marketing version (`CFBundleShortVersionString` from `Bundle.main`, or `1.32.3` in tests).
    public static var marketingVersion: String {
        if let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        return fallbackMarketingVersion
    }

    /// Active build number (`CFBundleVersion` from `Bundle.main`, or `"2"` in tests).
    public static var buildNumber: String {
        if let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        return "2"
    }

    /// HTTP User-Agent string used by addons, remote lossless/opus streamers, and API clients.
    public static var userAgent: String {
        "ReChord/v\(marketingVersion)"
    }

    /// Human-readable display label shown in Settings, Credits, and About views.
    public static var displayLabel: String {
        "ReChord Unofficial \(marketingVersion)"
    }

    /// Version label recorded in exported cross-platform backup files (`ReChordBackupFile.versionName`).
    public static var backupVersionName: String {
        "\(marketingVersion)-ios"
    }
}
