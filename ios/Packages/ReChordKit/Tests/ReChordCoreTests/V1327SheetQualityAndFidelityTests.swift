// ReChordCoreTests — Regression tests for sheet interruption recovery,
// upgrading-quality badge rules, and wired/speaker audio fidelity honesty.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import Testing

@Suite("Sheet Interruption, Quality Badge & Fidelity Hardening")
struct V1327SheetQualityAndFidelityTests {

    @Test("Interruption resolution unmounts stranded pending-open, closing, or half-dismissed sheets")
    func sheetInterruptionResolutionUnmountsStrandedStates() {
        // Pending open interrupted before .onAppear -> must unmount so MiniPlayer is never blocked
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: true,
                isOpening: true,
                isClosing: false,
                isDragging: false,
                hasPendingOpen: true,
                offset: 852,
                travel: 852
            ) == .unmountClosed
        )

        // Closing interrupted mid-flight -> unmount cleanly
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: false,
                isOpening: false,
                isClosing: true,
                isDragging: false,
                hasPendingOpen: false,
                offset: 200,
                travel: 852
            ) == .unmountClosed
        )

        // Pull-up drag interrupted while not expanded -> unmount cleanly
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: false,
                isOpening: false,
                isClosing: false,
                isDragging: true,
                hasPendingOpen: false,
                offset: 600,
                travel: 852
            ) == .unmountClosed
        )

        // Dragged > 50% down when interrupted -> unmount closed
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: true,
                isOpening: false,
                isClosing: false,
                isDragging: true,
                hasPendingOpen: false,
                offset: 500,
                travel: 852
            ) == .unmountClosed
        )
    }

    @Test("Interruption resolution snaps open slightly dragged sheets and leaves healthy states untouched")
    func sheetInterruptionResolutionProtectsHealthyPaths() {
        // Slight downward drag (< 50%) when interrupted -> snap back cleanly to open
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: true,
                isOpening: false,
                isClosing: false,
                isDragging: true,
                hasPendingOpen: false,
                offset: 90,
                travel: 852
            ) == .snapOpen
        )

        // Already settled fully open -> noOp
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: true,
                isExpanded: true,
                isOpening: false,
                isClosing: false,
                isDragging: false,
                hasPendingOpen: false,
                offset: 0,
                travel: 852
            ) == .noOp
        )

        // Already unmounted -> noOp
        #expect(
            NowPlayingSheetMotionMath.interruptionResolution(
                isMounted: false,
                isExpanded: false,
                isOpening: false,
                isClosing: false,
                isDragging: false,
                hasPendingOpen: false,
                offset: 0,
                travel: 852
            ) == .noOp
        )
    }

    @Test("Upgrading quality badge shows during upgrade or unconfirmed remote buffering, never on local files or mid-track seeks")
    func upgradingQualityBadgePolicy() {
        // Explicit seamless quality upgrade always shows badge even when preliminary AAC is confirmed
        #expect(
            PlaybackAudioFormat.shouldShowUpgradingBadge(
                isUpgradingQuality: true,
                isBuffering: false,
                hasConfirmedFormat: true,
                isLocalTrack: false
            )
        )

        // Initial remote buffering before format is measured shows upgrading badge
        #expect(
            PlaybackAudioFormat.shouldShowUpgradingBadge(
                isUpgradingQuality: false,
                isBuffering: true,
                hasConfirmedFormat: false,
                isLocalTrack: false
            )
        )

        // Mid-track scrub/rebuffer once format is already confirmed does NOT flicker back to upgrading
        #expect(
            !PlaybackAudioFormat.shouldShowUpgradingBadge(
                isUpgradingQuality: false,
                isBuffering: true,
                hasConfirmedFormat: true,
                isLocalTrack: false
            )
        )

        // Local disk tracks must NEVER flash "Upgrading quality", even while loading/buffering
        #expect(
            !PlaybackAudioFormat.shouldShowUpgradingBadge(
                isUpgradingQuality: false,
                isBuffering: true,
                hasConfirmedFormat: false,
                isLocalTrack: true
            )
        )

        // Settled playback with no upgrade never shows upgrading badge
        #expect(
            !PlaybackAudioFormat.shouldShowUpgradingBadge(
                isUpgradingQuality: false,
                isBuffering: false,
                hasConfirmedFormat: false,
                isLocalTrack: false
            )
        )
    }

    @Test("Wired headphones qualify for native-matched bit-perfect only when unmuted and rates match; speaker never fakes it")
    func wiredHeadphonesAndSpeakerFidelityHonesty() {
        // Wired dongle matching 44.1 kHz -> 44.1 kHz with Pure Path & bypassed DSP
        let matchedDongle = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .wiredHeadphones,
                outputPortName: "Headphones",
                sourceSampleRateHz: 44_100,
                outputSampleRateHz: 44_100,
                sourceBitDepth: 16,
                outputBitDepth: 24,
                dspBypassed: true,
                systemOutputVolume: 1.0,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(matchedDongle.isBitPerfectCandidate)
        #expect(matchedDongle.score == 100)
        #expect(matchedDongle.verification == .nativeRateMatch)
        #expect(matchedDongle.outputLabel == "CoreAudio Wired (Bit-Exact)")
        #expect(matchedDongle.verificationDetail.contains("CoreAudio Wired Direct"))

        // Wired dongle muted must deduct 100 points and NOT claim bit-perfect
        let mutedDongle = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .wiredHeadphones,
                outputPortName: "Headphones",
                sourceSampleRateHz: 44_100,
                outputSampleRateHz: 44_100,
                sourceBitDepth: 16,
                outputBitDepth: 24,
                dspBypassed: true,
                systemOutputVolume: 0.0,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(!mutedDongle.isBitPerfectCandidate)
        #expect(mutedDongle.score == 0)
        #expect(mutedDongle.verification == .modified)

        // Wired dongle resampled 96 kHz -> 48 kHz MUST NOT claim bit-perfect
        let resampledDongle = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .wiredHeadphones,
                outputPortName: "Headphones",
                sourceSampleRateHz: 96_000,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 24,
                outputBitDepth: 24,
                dspBypassed: true,
                systemOutputVolume: 1.0,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(!resampledDongle.isBitPerfectCandidate)
        #expect(resampledDongle.score == 92)

        // Built-in speaker resampled 96 kHz -> 48 kHz never claims bit-perfect
        let resampledSpeaker = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                outputPortName: "Speaker",
                sourceSampleRateHz: 96_000,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 24,
                outputBitDepth: 24,
                dspBypassed: true,
                systemOutputVolume: 1.0,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: false,
                purePathRequested: true
            )
        )
        #expect(!resampledSpeaker.isBitPerfectCandidate)
        #expect(resampledSpeaker.score == 92)
    }

    @Test("Fixed-48 kHz speaker verdict applies only when speaker outputs 48 kHz and resampling is the primary unmuted limitation")
    func fixed48kHzSpeakerVerdictPredicatePrecision() {
        // Speaker 44.1 kHz -> 48 kHz unmuted: primary limitation IS iOS fixed 48 kHz speaker rate.
        let speaker441To48Format = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 16,
            outputBitDepth: 32,
            routeKind: .speaker
        )
        let speaker441To48 = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                sourceSampleRateHz: 44_100,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 16,
                outputBitDepth: 32,
                dspBypassed: true,
                inAppSoftwareVolume: 1.0
            )
        )
        #expect(AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: speaker441To48, format: speaker441To48Format))

        // Speaker 48 kHz -> 44.1 kHz (output != 48 kHz): MUST NOT claim fixed at 48 kHz.
        let speaker48To441Format = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 44_100,
            sourceBitDepth: 16,
            outputBitDepth: 32,
            routeKind: .speaker
        )
        let speaker48To441 = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                sourceSampleRateHz: 48_000,
                outputSampleRateHz: 44_100,
                sourceBitDepth: 16,
                outputBitDepth: 32,
                dspBypassed: true,
                inAppSoftwareVolume: 1.0
            )
        )
        #expect(!AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: speaker48To441, format: speaker48To441Format))

        // Muted speaker (score == 0): mute takes precedence over fixed-48 kHz speaker explanation.
        let mutedSpeaker = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                sourceSampleRateHz: 44_100,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 16,
                outputBitDepth: 32,
                dspBypassed: true,
                inAppSoftwareVolume: 0.0
            )
        )
        #expect(mutedSpeaker.score == 0)
        #expect(!AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: mutedSpeaker, format: speaker441To48Format))

        // DSD decimated to PCM on speaker: DSD conversion takes precedence over resampling.
        let dsdSpeakerFormat = PlaybackAudioFormat(
            codecName: "DSD",
            sourceSampleRateHz: 2_822_400,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 1,
            outputBitDepth: 32,
            routeKind: .speaker,
            isDSD: true
        )
        let dsdSpeaker = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                sourceSampleRateHz: 2_822_400,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 1,
                outputBitDepth: 32,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                inAppSoftwareVolume: 1.0
            )
        )
        #expect(!AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: dsdSpeaker, format: dsdSpeakerFormat))

        // Bit-depth narrowing + resampling on speaker: precision narrowing takes precedence.
        let narrowedSpeakerFormat = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 16,
            routeKind: .speaker
        )
        let narrowedSpeaker = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .speaker,
                sourceSampleRateHz: 96_000,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 24,
                outputBitDepth: 16,
                dspBypassed: true,
                inAppSoftwareVolume: 1.0
            )
        )
        #expect(!AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: narrowedSpeaker, format: narrowedSpeakerFormat))
    }
}
