// ReChordCoreTests — Unit tests for device-aware Audio Output naming ("This iPhone" / "This iPad"),
// Audio Pipeline output summary formatting, and Tape Deck portrait layout preview geometry parity.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordSkinMath
import Testing

@Suite("Audio Output Labels & Tape Deck Portrait Preview Parity")
struct AudioOutputAndTapePreviewTests {
    // MARK: - Device-Aware Built-In & Route Naming

    @Test("Built-in speaker resolves to This iPhone on phone and This iPad on pad")
    func builtInSpeakerLabelsByFormFactor() {
        for raw in ["", "Speaker", "iPhone Speaker", "iPad Speaker", "Receiver", "Built-in Speaker", "This phone"] {
            let phoneName = AudioOutputLabelFormatter.displayName(
                routeKind: .speaker,
                rawPortName: raw,
                formFactor: .phone
            )
            let padName = AudioOutputLabelFormatter.displayName(
                routeKind: .speaker,
                rawPortName: raw,
                formFactor: .pad
            )
            #expect(phoneName == "This iPhone", "Expected 'This iPhone' for raw='\(raw)', got '\(phoneName)'")
            #expect(padName == "This iPad", "Expected 'This iPad' for raw='\(raw)', got '\(padName)'")
        }
    }

    @Test("External routes preserve device names and apply clean localized fallbacks")
    func externalRoutesPreserveRealNames() {
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .bluetooth,
                rawPortName: "AirPods Pro",
                formFactor: .phone
            ) == "AirPods Pro"
        )
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .airPlay,
                rawPortName: "Living Room HomePod",
                formFactor: .pad
            ) == "Living Room HomePod"
        )
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .usbDAC,
                rawPortName: "FiiO KA17",
                formFactor: .phone
            ) == "FiiO KA17"
        )
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .usbDAC,
                rawPortName: "",
                formFactor: .phone
            ) == "USB Audio"
        )
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .wiredHeadphones,
                rawPortName: "Headphones",
                formFactor: .phone
            ) == "Wired headphones"
        )
        #expect(
            AudioOutputLabelFormatter.displayName(
                routeKind: .hdmi,
                rawPortName: "HDMI",
                formFactor: .pad
            ) == "HDMI"
        )
    }

    @Test("Audio Pipeline row summary includes lossless bit depth and omits bit depth for lossy streams")
    func pipelineRowSummaryFormatting() {
        let lossless = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17"
        )
        let losslessSummary = AudioOutputLabelFormatter.pipelineRowSummary(for: lossless)
        #expect(losslessSummary.contains("FLAC"))
        #expect(losslessSummary.contains("24-bit"))
        #expect(losslessSummary.contains("96"))

        let lossy = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 16,
            outputBitDepth: 16,
            routeKind: .speaker,
            outputPortName: "Speaker"
        )
        let lossySummary = AudioOutputLabelFormatter.pipelineRowSummary(for: lossy)
        #expect(lossySummary.contains("AAC"))
        #expect(!lossySummary.contains("16-bit"))
    }

    // MARK: - Tape Deck Portrait Preview Geometry Parity

    @Test("Tape Deck portrait layout preview with maxBottom 548 matches full-screen unshrunk reel radius")
    func tapeDeckPortraitPreviewMatchesFullScreenReels() {
        let fullStage = TapeReelsGeometry(
            stageSize: SkinSize(width: 400, height: 860),
            layout: .portrait,
            maxBottom: 560
        )
        let previewStage = TapeReelsGeometry(
            stageSize: SkinSize(width: 400, height: 860),
            layout: .portrait,
            maxBottom: 548
        )
        let legacyClampedStage = TapeReelsGeometry(
            stageSize: SkinSize(width: 400, height: 440),
            layout: .portrait
        )

        #expect(abs(previewStage.radius - fullStage.radius) < 0.5)
        #expect(previewStage.radius > legacyClampedStage.radius * 1.10)
    }
}
