// ReChordAudioTests — Unit tests for Apple Spatial Audio / Dolby Atmos route metadata,
// in-app Spatial Audio effect gating (Pure Path & native Atmos), and live spatial capability updates.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Spatial Audio & Dolby Atmos Routing")
struct SpatialAudioRoutingTests {

    @Test("AudioSpatialRenderingMode reports spatial/Atmos flags and display labels accurately")
    func renderingModeLabels() {
        #expect(!AudioSpatialRenderingMode.notApplicable.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.notApplicable.displayLabel == nil)

        #expect(!AudioSpatialRenderingMode.monoStereo.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.monoStereo.displayLabel == nil)

        #expect(AudioSpatialRenderingMode.surround.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.surround.displayLabel == "Surround")

        #expect(AudioSpatialRenderingMode.spatialAudio.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.spatialAudio.displayLabel == "Apple Spatial Audio")

        #expect(AudioSpatialRenderingMode.dolbyAudio.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.dolbyAudio.displayLabel == "Dolby Audio")

        #expect(AudioSpatialRenderingMode.dolbyAtmos.isSpatialOrAtmos)
        #expect(AudioSpatialRenderingMode.dolbyAtmos.displayLabel == "Dolby Atmos")
    }

    @Test("AudioRouteSnapshot defaults spatial capabilities to inactive")
    func routeSnapshotDefaults() {
        let snapshot = AudioRouteSnapshot(
            routeKind: .speaker,
            portName: "Speaker",
            hardwareSampleRateHz: 48_000,
            systemOutputVolume: 0.5
        )
        #expect(!snapshot.isSpatialAudioEnabled)
        #expect(snapshot.renderingMode == .notApplicable)
    }

    @Test("ReChordPlayerEngine handles spatialCapabilitiesChanged and gates in-app Spatial Audio on Pure Path & Atmos")
    @MainActor
    func playerEngineSpatialStateAndCapabilityUpdate() {
        let suite = "rechord.audio.spatial.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)

        // Default: spatial audio off
        #expect(!engine.isSpatialAudioEffectActive)
        #expect(!engine.isAppleSpatialAudioActive)
        #expect(engine.activeSystemSpatialLabel == nil)

        // Turn on in-app Spatial Audio on CoreAudio path
        settings.spatialAudio = true
        engine.syncDspSettings()
        #expect(engine.isSpatialAudioEffectActive)

        // Pure Path bypasses in-app Spatial Audio and Apple Spatial labeling
        settings.purePathBitPerfect = true
        engine.syncDspSettings()
        #expect(!engine.isSpatialAudioEffectActive)

        // Disable Pure Path and simulate AirPods Spatial Audio capability notification
        settings.purePathBitPerfect = false
        engine.syncDspSettings()
        let airPodsSpatial = AudioRouteSnapshot(
            routeKind: .bluetooth,
            portName: "AirPods Pro",
            hardwareSampleRateHz: 48_000,
            systemOutputVolume: 0.65,
            isSpatialAudioEnabled: true,
            renderingMode: .spatialAudio
        )
        engine.handleAudioSessionEvent(.spatialCapabilitiesChanged(snapshot: airPodsSpatial))
        #expect(engine.currentRouteSnapshot.isSpatialAudioEnabled)
        #expect(engine.currentRouteSnapshot.renderingMode == .spatialAudio)
        #expect(engine.isAppleSpatialAudioActive)
        #expect(engine.activeSystemSpatialLabel == "Apple Spatial Audio")

        // Native Dolby Atmos stream pauses in-app widener and labels Dolby Atmos
        engine.activeFormat = PlaybackAudioFormat(
            codecName: "Dolby Atmos (E-AC-3)",
            channelCount: 6,
            routeKind: .bluetooth,
            outputPortName: "AirPods Pro",
            isDolbyAtmos: true
        )
        engine.syncDspSettings()
        #expect(!engine.isSpatialAudioEffectActive)
        #expect(engine.activeSystemSpatialLabel == "Dolby Atmos")
    }
}
