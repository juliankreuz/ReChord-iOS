// ReChordCoreTests — Phase 2 Equalizer, Speed & Pitch, and Playback Page localization & model parity tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Phase 2 — Equalizer Presets, Speed/Pitch & iOS Playback Copy Parity")
struct Phase2ParityTests {

    private func loadLocalizableStrings() throws -> [String: [String: Any]] {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = iosRoot.appendingPathComponent("App/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(root["strings"] as? [String: [String: Any]])
    }

    @Test("Every EqualizerPreset localizationKey exists across all 20 locales")
    func equalizerPresetKeysAll20Locales() throws {
        let strings = try loadLocalizableStrings()
        for preset in EqualizerPreset.allCases {
            let entry = try #require(strings[preset.localizationKey], "Missing key \(preset.localizationKey)")
            let locs = try #require(entry["localizations"] as? [String: [String: Any]])
            #expect(locs.count == 20, "Key \(preset.localizationKey) has \(locs.count) locales instead of 20")
        }
    }

    @Test("Phase 2 iOS Pure Path & Playback keys exist across all 20 locales without Android driver copy")
    func phase2LocalizationKeysAndIosCopy() throws {
        let strings = try loadLocalizableStrings()
        let requiredKeys = [
            "usb_dac_audio_subtitle",
            "speed_pitch_bit_perfect_bypassed",
            "equalizer_pure_path_bypassed_auto",
            "equalizer_pure_path_bypassed_manual",
            "pure_path_always_bypass",
            "pure_path_always_bypass_subtitle",
            "pure_path_usb_auto_active",
            "usb_dop_title",
            "usb_dop_subtitle",
            "gapless_playback_subtitle",
            "equalizer_save_preset_hint",
            "equalizer_delete_preset_confirm",
            "audio_pipeline_idle",
        ]
        for key in requiredKeys {
            let entry = try #require(strings[key], "Missing key \(key)")
            let locs = try #require(entry["localizations"] as? [String: [String: Any]])
            #expect(locs.count == 20, "Key \(key) has \(locs.count) locales instead of 20")
        }

        let usbEn = ((strings["usb_dac_audio_subtitle"]?["localizations"] as? [String: [String: Any]])?["en"]?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
        #expect(usbEn.contains("Pure Path"))
        #expect(!usbEn.localizedCaseInsensitiveContains("wired Hi-Res"))
        #expect(!usbEn.localizedCaseInsensitiveContains("USB driver"))

        let speedBypassEn = ((strings["speed_pitch_bit_perfect_bypassed"]?["localizations"] as? [String: [String: Any]])?["en"]?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
        #expect(speedBypassEn.contains("Pure Path"))
        #expect(!speedBypassEn.localizedCaseInsensitiveContains("Direct USB"))
    }

    @Test("PlaybackTuning.speedPresets matches Android 4-pill preset bar")
    func speedPresetsMatchAndroid() {
        #expect(PlaybackTuning.speedPresets == [0.75, 1.0, 1.25, 1.5])
    }
}
