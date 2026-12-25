// ReChordUI — Audio Pipeline Pop-Up Card matching Android `AudioPipelineDialog.kt` & `AudioPopupCard.kt`.
// Features frosted dark popup card, 270° Fidelity gauge, and 5-stage animated signal-flow chain:
// Track Info -> Decoder -> Resampler / DSD to PCM -> DSP -> Output Device.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordDesignSystem
import SwiftUI

// MARK: - PreferenceKey for 5-Stage Signal Bus Coordinates

private struct PipelineStageCentersKey: PreferenceKey {
    static let defaultValue: [Int: CGPoint] = [:]
    static func reduce(value: inout [Int: CGPoint], nextValue: () -> [Int: CGPoint]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - In-Player Frosted Pop-Up Overlay (Android AudioPopupCard Parity)

public struct AudioPipelinePopupOverlay: View {
    public let player: ReChordPlayerEngine
    public let reduceMotion: Bool
    public let reduceDynamicBlur: Bool
    public let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var appeared = false
    @State private var isDismissing = false
    @GestureState private var isPopupDragAlive = false
    @State private var popupDragAxis: NowPlayingSheetDragAxis = .undecided
    @State private var popupDragOffsetY: CGFloat = 0
    @State private var isScrollAtTop = true
    @State private var headerMaxY: CGFloat = 0

    public init(
        player: ReChordPlayerEngine,
        reduceMotion: Bool = false,
        reduceDynamicBlur: Bool = false,
        onDismiss: @escaping () -> Void
    ) {
        self.player = player
        self.reduceMotion = reduceMotion
        self.reduceDynamicBlur = reduceDynamicBlur
        self.onDismiss = onDismiss
    }

    private var effectiveReduceMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    public var body: some View {
        GeometryReader { geo in
            let compactHeight = geo.size.height < 480
            let popupWidth = min(336, max(260, geo.size.width - 28))
            let bodyMaxHeight = min(450, max(160, geo.size.height - (compactHeight ? 148 : 200)))

            let liveScrimOpacity = appeared
                ? GestureNavigationMath.scrimOpacity(
                    baseOpacity: 0.45,
                    offset: Double(popupDragOffsetY),
                    travel: 260.0
                )
                : 0.0
            let dragScale = effectiveReduceMotion
                ? 1.0
                : GestureNavigationMath.fullScreenPullScale(
                    offsetY: Double(popupDragOffsetY),
                    travel: 320.0,
                    minScale: 0.93
                )

            ZStack {
                Color.black.opacity(liveScrimOpacity)
                    .ignoresSafeArea()
                    .onTapGesture { dismissAnimated() }
                    .accessibilityHidden(true)

                AudioPipelineCardContent(
                    player: player,
                    reduceMotion: effectiveReduceMotion,
                    reduceDynamicBlur: reduceDynamicBlur,
                    compactHeight: compactHeight,
                    bodyMaxHeight: bodyMaxHeight,
                    showHardwareToggles: false,
                    onHeaderMaxYChange: { newMaxY in
                        if abs(newMaxY - headerMaxY) > 1 {
                            headerMaxY = newMaxY
                        }
                    },
                    onScrollAtTopChange: { atTop in
                        if isScrollAtTop != atTop {
                            isScrollAtTop = atTop
                        }
                    },
                    onDone: { dismissAnimated() }
                )
                .frame(width: popupWidth)
                .scaleEffect((appeared ? 1.0 : 0.94) * CGFloat(dragScale))
                .opacity(appeared ? 1.0 : 0.0)
                .offset(y: effectiveReduceMotion ? 0 : max(0, popupDragOffsetY))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10, coordinateSpace: .global)
                        .updating($isPopupDragAlive) { _, alive, _ in
                            alive = true
                        }
                        .onChanged { value in
                            guard !isDismissing else { return }
                            if popupDragAxis == .undecided {
                                let startedOnHeader = headerMaxY > 0 && value.startLocation.y <= headerMaxY
                                guard startedOnHeader || isScrollAtTop else {
                                    popupDragAxis = .rejected
                                    return
                                }
                                let resolved = GestureNavigationMath.resolveVerticalDismissAxis(
                                    dx: Double(value.translation.width),
                                    dy: Double(value.translation.height)
                                )
                                guard resolved != .undecided else { return }
                                popupDragAxis = resolved
                            }
                            guard popupDragAxis == .dismiss else { return }
                            popupDragOffsetY = max(0, value.translation.height)
                        }
                        .onEnded { value in
                            let latched = popupDragAxis
                            popupDragAxis = .undecided
                            guard !isDismissing else { return }
                            guard latched == .dismiss else {
                                resetPopupDragOffset()
                                return
                            }
                            if GestureNavigationMath.shouldCommitVerticalDismiss(
                                offsetY: max(0, Double(value.translation.height)),
                                velocityY: Double(value.velocity.height),
                                distanceThreshold: 84.0,
                                velocityThreshold: 480.0
                            ) {
                                dismissAnimated()
                            } else {
                                resetPopupDragOffset()
                            }
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: isPopupDragAlive) { _, alive in
            if !alive && !isDismissing && (popupDragAxis != .undecided || popupDragOffsetY != 0) {
                popupDragAxis = .undecided
                resetPopupDragOffset()
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismissAnimated() }
        .onAppear {
            if effectiveReduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
    }

    private func resetPopupDragOffset() {
        guard popupDragOffsetY != 0 else { return }
        if effectiveReduceMotion {
            popupDragOffsetY = 0
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                popupDragOffsetY = 0
            }
        }
    }

    private func dismissAnimated() {
        guard !isDismissing else { return }
        isDismissing = true
        if effectiveReduceMotion {
            onDismiss()
            return
        }
        withAnimation(.easeIn(duration: 0.16)) {
            appeared = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            onDismiss()
        }
    }
}

// MARK: - Sheet Entry Point (Settings & Direct Modal Callers)

public struct AudioPipelineSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rechordReduceDynamicBlur) private var envReduceDynamicBlur
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var reduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var reduceBlur: Bool {
        envReduceDynamicBlur || player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    public var body: some View {
        GeometryReader { geo in
            let compactHeight = geo.size.height < 480
            let popupWidth = min(360, max(280, geo.size.width - 24))
            let bodyMaxHeight = min(560, max(220, geo.size.height - (compactHeight ? 136 : 168)))

            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()

                AudioPipelineCardContent(
                    player: player,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    compactHeight: compactHeight,
                    bodyMaxHeight: bodyMaxHeight,
                    showHardwareToggles: true,
                    onDone: { dismiss() }
                )
                .frame(width: popupWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Core Frosted Audio Pipeline Card (Exact Android AudioPipelineDialog.kt Parity)

private struct AudioPipelineCardContent: View {
    let player: ReChordPlayerEngine
    let reduceMotion: Bool
    let reduceDynamicBlur: Bool
    let compactHeight: Bool
    let bodyMaxHeight: CGFloat
    let showHardwareToggles: Bool
    var onHeaderMaxYChange: ((CGFloat) -> Void)? = nil
    var onScrollAtTopChange: ((Bool) -> Void)? = nil
    let onDone: () -> Void

    @State private var stageCenters: [Int: CGPoint] = [:]
    @State private var animatedScore: Double = 0
    @State private var pulseStartDate: Date = .now

    private let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private let coordinateSpaceName = "AudioPipelineFlowSpace"

    private var assessment: AudioFidelity.Assessment { player.fidelityAssessment }
    private var format: PlaybackAudioFormat { player.activeFormat }
    private var route: AudioRouteSnapshot { player.currentRouteSnapshot }
    private var isSignalActive: Bool { player.isPlaying && !reduceMotion }

    private var scoreAccent: Color {
        switch assessment.score {
        case 95...100: return ReChordPalette.verifiedGreen
        case 75..<95: return ReChordPalette.hiResGold
        default: return ReChordPalette.warningAmber
        }
    }

    private var badgeColor: Color {
        if assessment.isBitPerfectCandidate {
            return ReChordPalette.verifiedGreen
        }
        return scoreAccent
    }

    private var activeSourceName: String {
        if let name = player.activeStreamSourceName, !name.isEmpty {
            if (player.activeStreamSourceKind == .addon || player.activeStreamSourceKind == .qobuz)
                && player.currentSong?.sourceKind == .youtube {
                return "\(name) (Direct Source)"
            }
            return name
        }
        guard let kind = player.activeStreamSourceKind ?? player.currentSong?.sourceKind else { return "—" }
        switch kind {
        case .local: return "Local Music"
        case .download: return "Downloads"
        case .youtube: return "YouTube Music"
        case .jiosaavn: return "JioSaavn"
        case .addon: return "Open Add-on"
        case .qobuz: return "Qobuz"
        case .webdav: return "WebDAV"
        case .jellyfin: return "Jellyfin"
        case .smb: return "SMB"
        }
    }

    private var deviceDisplayName: String {
        ReChordAudioOutputLabels.displayName(
            routeKind: format.routeKind,
            rawPortName: format.outputPortName
        )
    }

    private var routeTypeLabel: String {
        switch format.routeKind {
        case .usbDAC: return "USB"
        case .wiredHeadphones: return "Wired"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .speaker: return ReChordAudioOutputLabels.currentFormFactor == .pad ? "iPad Speaker" : "iPhone Speaker"
        case .unknown: return "Audio Output"
        }
    }

    private var channelsText: String {
        switch format.channelCount {
        case 1: return ReChordL10n.string("mono", fallback: "Mono")
        case 2: return ReChordL10n.string("stereo", fallback: "Stereo")
        case let n where n > 2: return "\(n) (Surround)"
        default: return "—"
        }
    }

    private var pcmDataRateText: String {
        guard format.isLossless,
              let rate = format.sourceSampleRateHz, rate > 0 else { return "—" }
        let bits = format.sourceBitDepth ?? 16
        let channels = max(1, format.channelCount)
        let kbps = (rate * bits * channels) / 1000
        return kbps > 0 ? "\(kbps) kbps" : "—"
    }

    private var buffersText: String {
        let dur = route.ioBufferDurationSeconds
        let rate = Double(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        guard dur.isFinite, rate.isFinite, dur > 0, rate > 0 else { return "—" }
        let frames = ReChordSafeMath.safeRoundedInt(dur * rate, min: 0, max: 1_000_000)
        let ms = ReChordSafeMath.safeRoundedInt(dur * 1000.0, min: 0, max: 100_000)
        return "\(ms) ms (\(frames) frames)"
    }

    private var loudnessGainText: String {
        let rgOn = player.settings.replayGainEnabled && player.settings.replayGainMode != .off
        guard rgOn else { return ReChordL10n.string("off", fallback: "Off") }
        guard let db = player.activeLoudnessGainDb else { return "—" }
        let formatted = String(format: "%+.1f dB", db)
        if let src = player.activeLoudnessSource, !src.isEmpty {
            return "\(formatted) · \(src)"
        }
        return formatted
    }

    private var bitExactVerdict: String {
        if assessment.isBitPerfectCandidate {
            if assessment.isMqaPassthrough {
                return "Yes (CoreAudio USB MQA Passthrough)"
            }
            return format.isDoPActive ? "Yes (CoreAudio USB DoP)" : "Yes (CoreAudio USB native rate)"
        }
        if let firstDeduction = assessment.deductions.first {
            return "No — \(firstDeduction.label)"
        }
        return assessment.verificationDetail
    }

    var body: some View {
        VStack(spacing: 0) {
            // Centered header (Android AudioPopupCard.kt L91-116)
            VStack(spacing: 4) {
                Text(ReChordL10n.string("audio_pipeline", fallback: "Audio Pipeline"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(ReChordL10n.string("audio_pipeline_subtitle", fallback: "Live signal path, decoder to output"))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.70))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, compactHeight ? 12 : 18)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .global).maxY
            } action: { newMaxY in
                onHeaderMaxYChange?(newMaxY)
            }

            // Scrollable body with animated 5-stage signal bus
            ScrollView(.vertical, showsIndicators: false) {
                ZStack(alignment: .topLeading) {
                    TimelineView(.animation(paused: !isSignalActive)) { timeline in
                        let elapsed = isSignalActive
                            ? timeline.date.timeIntervalSince(pulseStartDate)
                            : 0
                        let progress = isSignalActive
                            ? (elapsed.truncatingRemainder(dividingBy: 2.4)) / 2.4
                            : 0
                        signalFlowCanvas(progress: progress, active: isSignalActive)
                            .allowsHitTesting(false)
                    }

                    VStack(spacing: 0) {
                        fidelitySummaryCard

                        pipelineRule
                        trackInfoStage

                        pipelineRule
                        decoderStage

                        pipelineRule
                        resamplerStage

                        pipelineRule
                        dspStage

                        pipelineRule
                        outputDeviceStage

                        if showHardwareToggles {
                            pipelineRule
                            hardwareTogglesSection
                        }
                    }
                }
                .coordinateSpace(name: coordinateSpaceName)
                .onPreferenceChange(PipelineStageCentersKey.self) { centers in
                    if centers != stageCenters {
                        stageCenters = centers
                    }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top <= 1.0
            } action: { _, isAtTop in
                onScrollAtTopChange?(isAtTop)
            }
            .frame(maxHeight: bodyMaxHeight)

            // Full-width hairline + full-bleed Done button (Android AudioPopupCard.kt L127-128)
            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(height: 0.5)

            Button(action: onDone) {
                Text(ReChordL10n.string("done", fallback: "Done"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(cardSurface)
        .clipShape(cardShape)
        .overlay(
            cardShape
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        .onAppear {
            pulseStartDate = .now
            if reduceMotion {
                animatedScore = Double(assessment.score)
            } else {
                withAnimation(.easeOut(duration: 0.65)) {
                    animatedScore = Double(assessment.score)
                }
            }
        }
        .onChange(of: assessment.score) { _, newValue in
            if reduceMotion {
                animatedScore = Double(newValue)
            } else {
                withAnimation(.easeOut(duration: 0.50)) {
                    animatedScore = Double(newValue)
                }
            }
        }
    }

    @ViewBuilder
    private var cardSurface: some View {
        if reduceDynamicBlur {
            Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
        } else {
            ZStack {
                Color(red: 20 / 255, green: 20 / 255, blue: 22 / 255).opacity(0.86)
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }

    // MARK: - Fidelity Summary Card (270° Open Arc Gauge)

    private var fidelitySummaryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    // Track arc (270° starting at 135°)
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(135))

                    let fraction = max(0, min(1, animatedScore / 100.0)) * 0.75
                    if fraction > 0 {
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(scoreAccent.opacity(0.16), style: StrokeStyle(lineWidth: 11, lineCap: .round))
                            .rotationEffect(.degrees(135))
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(scoreAccent.opacity(0.94), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(135))
                    }

                    VStack(spacing: 0) {
                        Text("\(Int(animatedScore.rounded()))")
                            .font(.system(size: 25, weight: .bold).monospacedDigit())
                            .foregroundStyle(scoreAccent)
                        Text("/ 100")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(width: 78, height: 78)

                VStack(alignment: .leading, spacing: 2) {
                    Text("FIDELITY")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.50))

                    Text(assessment.grade)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    Text(assessment.outputLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(badgeColor.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(badgeColor.opacity(0.35), lineWidth: 0.5))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !assessment.activeEffects.isEmpty {
                Text(assessment.activeEffects.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.top, 10)
            }

            let topDeductions = Array(assessment.deductions.sorted { $0.points > $1.points }.prefix(3))
            if topDeductions.isEmpty {
                Text(assessment.verificationDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.top, 8)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 1)
                    .padding(.top, 12)
                    .padding(.bottom, 6)

                ForEach(topDeductions) { deduction in
                    HStack(alignment: .top, spacing: 10) {
                        Text(deduction.label)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("−\(deduction.points)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color(red: 1.0, green: 184 / 255, blue: 107 / 255))
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    // MARK: - 5 Pipeline Stages

    private var trackInfoStage: some View {
        let formatLabel = format.codecName?.uppercased() ?? "—"
        let bitDepthLabel: String = {
            guard format.isLossless, let bits = format.sourceBitDepth, bits > 0 else { return "—" }
            return "\(bits)-bit"
        }()
        let sampleRateLabel = format.sourceSampleRateHz.map(AudioFidelity.formatRate) ?? "—"
        let bitrateLabel = format.bitrateKbps.flatMap { $0 > 0 ? "\($0) kbps" : nil } ?? "—"

        return pipelineStage(
            index: 0,
            systemImage: "doc.fill",
            title: ReChordL10n.string("pipeline_track_info", fallback: "Track Info")
        ) {
            pipelineRow(ReChordL10n.string("pipeline_source", fallback: "Source"), activeSourceName)
            pipelineRow(ReChordL10n.string("pipeline_format", fallback: "Format"), formatLabel)
            pipelineRow(ReChordL10n.string("pipeline_bit_depth", fallback: "Bit Depth"), bitDepthLabel)
            pipelineRow(ReChordL10n.string("pipeline_sample_rate", fallback: "Sample Rate"), sampleRateLabel)
            pipelineRow(ReChordL10n.string("pipeline_bitrate", fallback: "Bitrate"), bitrateLabel)
            pipelineRow(ReChordL10n.string("pipeline_pcm_data_rate", fallback: "PCM Data Rate"), pcmDataRateText)
            pipelineRow(ReChordL10n.string("pipeline_channels", fallback: "Channels"), channelsText)
        }
    }

    private var decoderStage: some View {
        let decodedRate = format.sourceSampleRateHz.map(AudioFidelity.formatRate)
        let decodedFormat: String = {
            if format.isDSD {
                return format.isDoPActive ? "DoP 24-bit PCM" : "Float32 PCM / 176.4 kHz"
            }
            if player.isUsingRemoteTransport {
                return decodedRate.map { "CoreMedia PCM / \($0)" } ?? "CoreMedia PCM"
            }
            return decodedRate.map { "Float32 PCM / \($0)" } ?? "Float32 PCM"
        }()

        return pipelineStage(
            index: 1,
            systemImage: "cpu",
            title: ReChordL10n.string("pipeline_decoder", fallback: "Decoder")
        ) {
            pipelineRow(ReChordL10n.string("pipeline_decoder_name", fallback: "Decoder Name"), player.activeDecoderName)
            pipelineRow(ReChordL10n.string("pipeline_format", fallback: "Format"), decodedFormat)
        }
    }

    private var resamplerStage: some View {
        let inRate = format.sourceSampleRateHz
        let outRate = format.outputSampleRateHz ?? route.hardwareSampleRateHz
        let isPassthrough = inRate != nil && inRate == outRate
        let ioRateText: String = {
            if let inRate {
                return "\(AudioFidelity.formatRate(inRate)) → \(AudioFidelity.formatRate(outRate))"
            }
            return "— → \(AudioFidelity.formatRate(outRate))"
        }()
        let typeText: String = {
            if format.isDSD && !format.isDoPActive {
                return "FIR decimation (native)"
            }
            guard inRate != nil else { return "—" }
            return isPassthrough ? "None" : "CoreAudio Converter"
        }()
        let qualityText: String = {
            if format.isDSD && !format.isDoPActive {
                return "DSD to PCM"
            }
            guard inRate != nil else { return "—" }
            return isPassthrough ? "Passthrough" : "Resampled"
        }()

        return pipelineStage(
            index: 2,
            systemImage: "slider.horizontal.3",
            title: (format.isDSD && !format.isDoPActive)
                ? "DSD to PCM"
                : ReChordL10n.string("pipeline_resampler", fallback: "Resampler")
        ) {
            pipelineRow(ReChordL10n.string("pipeline_io_rate", fallback: "I/O Rate"), ioRateText)
            pipelineRow(ReChordL10n.string("pipeline_type", fallback: "Type"), typeText)
            pipelineRow(ReChordL10n.string("pipeline_cutoff", fallback: "Cutoff"), format.isDSD ? "28.0 kHz" : "—")
            pipelineRow(ReChordL10n.string("pipeline_quality", fallback: "Quality"), qualityText)
        }
    }

    private var dspStage: some View {
        let bypassed = player.isEffectivePurePathActive || player.isUsingRemoteTransport
        let dspRateText = AudioFidelity.formatRate(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        let eqText = (!bypassed && player.settings.eqEnabled)
            ? player.activeEqualizerStatusLabel
            : "Flat"
        let outputApiText: String = {
            if player.isUsingRemoteTransport {
                return "AVPlayer (CoreMedia)"
            }
            return player.isDirectOutputGraphActive
                ? "AVAudioEngine (Direct Output)"
                : "AVAudioEngine (CoreAudio)"
        }()

        return pipelineStage(
            index: 3,
            systemImage: "waveform",
            title: ReChordL10n.string("pipeline_dsp", fallback: "DSP")
        ) {
            pipelineRow(
                ReChordL10n.string("pipeline_pcm_format", fallback: "PCM Format"),
                bypassed ? "Bypassed" : "Float32"
            )
            pipelineRow(ReChordL10n.string("pipeline_sample_rate", fallback: "Sample Rate"), dspRateText)
            if bypassed {
                pipelineRow(
                    "Processing",
                    player.isAutoUsbPurePathActive ? "Auto-Bypassed (USB DAC)" : "Bypassed"
                )
            } else {
                pipelineRow(ReChordL10n.string("pipeline_loudness_gain", fallback: "Gain"), loudnessGainText)
                pipelineRow(ReChordL10n.string("pipeline_eq_preset", fallback: "EQ Preset"), eqText)
                pipelineRow(ReChordL10n.string("pipeline_buffers", fallback: "Buffers"), buffersText)
            }
            pipelineRow(ReChordL10n.string("pipeline_output_api", fallback: "Output API"), outputApiText)
            pipelineRow(ReChordL10n.string("pipeline_bit_exact", fallback: "Bit-exact"), bitExactVerdict)
        }
    }

    private var outputDeviceStage: some View {
        let outRate = AudioFidelity.formatRate(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        let volPct = ReChordSafeMath.safeRoundedInt(Double(format.systemOutputVolume) * 100.0, min: 0, max: 100)
        let volumeText: String = {
            if format.routeKind == .usbDAC && volPct > 0 && volPct < 100 {
                return "\(volPct)% (iOS / UAC2)"
            }
            return "\(volPct)%"
        }()
        let usbModeText: String = {
            if player.isDirectOutputGraphActive && player.settings.shouldMatchNativeSampleRate(for: .usbDAC) {
                return "CoreAudio UAC2 Direct"
            }
            if player.settings.shouldMatchNativeSampleRate(for: .usbDAC) {
                return "CoreAudio UAC2 Native Rate"
            }
            return "Standard CoreAudio"
        }()

        return pipelineStage(
            index: 4,
            systemImage: "speaker.wave.2.fill",
            title: ReChordL10n.string("pipeline_output_device", fallback: "Output Device")
        ) {
            pipelineRow(ReChordL10n.string("pipeline_device_name", fallback: "Device Name"), deviceDisplayName)
            pipelineRow("Route", routeTypeLabel)
            pipelineRow("CoreAudio", "Float32 / \(outRate) / \(channelsText)")
            pipelineRow("Volume", volumeText)
            if format.routeKind == .usbDAC {
                pipelineRow(
                    ReChordL10n.string("pipeline_usb_mode", fallback: "USB mode"),
                    usbModeText
                )
            }
            Text("CoreAudio UAC2 switches USB DAC sample rates natively and controls compatible DAC hardware volume directly. Set the DAC to \"Other Device\" in iOS Headphone Safety for full headroom; DoP & MQA require 100% volume.")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.54))
                .padding(.top, 3)
        }
    }

    private var hardwareTogglesSection: some View {
        VStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { player.settings.usbDacAutoPurePath },
                set: { newValue in
                    player.settings.usbDacAutoPurePath = newValue
                    player.applyOutputRoutingSettings()
                }
            )) {
                Text(ReChordL10n.string("usb_dac_auto_pure_path", fallback: "Auto Pure Path on USB DAC"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(Color(white: 0.45))

            Toggle(isOn: Binding(
                get: { player.settings.purePathBitPerfect },
                set: { newValue in
                    player.settings.purePathBitPerfect = newValue
                    player.applyOutputRoutingSettings()
                }
            )) {
                Text("Pure Path (Always Bypass DSP)")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(Color(white: 0.45))

            Toggle(isOn: Binding(
                get: { player.settings.nativeSampleRateMatching },
                set: { newValue in
                    player.settings.nativeSampleRateMatching = newValue
                    player.applyOutputRoutingSettings()
                }
            )) {
                Text("Native USB DAC Rate Matching")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(Color(white: 0.45))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Stage Primitives & Animated Signal Flow Canvas

    private func pipelineStage<Content: View>(
        index: Int,
        systemImage: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 1.2)
                    .frame(width: 23, height: 23)
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .frame(width: 24, height: 24)
            .background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(coordinateSpaceName))
                    Color.clear.preference(
                        key: PipelineStageCentersKey.self,
                        value: [index: CGPoint(x: frame.midX, y: frame.midY)]
                    )
                }
            )

            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.top, 4)

                VStack(alignment: .leading, spacing: 2.5) {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
    }

    private func pipelineRow(_ label: String, _ value: String) -> some View {
        (
            Text("\(label): ")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)
            + Text(value)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(.white.opacity(0.82))
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pipelineRule: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(height: 0.5)
            .padding(.leading, 52)
            .padding(.trailing, 16)
    }

    private func signalFlowCanvas(progress: Double, active: Bool) -> some View {
        Canvas { context, _ in
            guard let p0 = stageCenters[0],
                  let p1 = stageCenters[1],
                  let p2 = stageCenters[2],
                  let p3 = stageCenters[3],
                  let p4 = stageCenters[4] else { return }

            let points = [p0, p1, p2, p3, p4]
            let xCenter = p0.x
            let totalHeight = p4.y - p0.y
            guard totalHeight > 0 else { return }

            let nodeRadius: CGFloat = 11.5
            let busAlpha = active ? 0.28 : 0.18

            // 1. Static vertical bus segments connecting stage nodes
            for i in 0..<(points.count - 1) {
                let yStart = points[i].y + nodeRadius
                let yEnd = points[i + 1].y - nodeRadius
                guard yEnd > yStart else { continue }
                var path = Path()
                path.move(to: CGPoint(x: xCenter, y: yStart))
                path.addLine(to: CGPoint(x: xCenter, y: yEnd))
                context.stroke(path, with: .color(.white.opacity(busAlpha)), lineWidth: 2)
                if active {
                    context.stroke(path, with: .color(.white.opacity(0.06)), lineWidth: 4.5)
                }
            }

            // 2. Travelling signal energy pulse + per-node activation halo while playing
            guard active, progress <= 0.95 else { return }
            let visibility = progress <= 0.85 ? 1.0 : max(0, 1.0 - (progress - 0.85) / 0.10)
            guard visibility > 0.01 else { return }
            let s = min(1, max(0, progress / 0.85))
            let yPulse = p0.y + s * totalHeight
            let tailLength: CGFloat = 38
            let leadLength: CGFloat = 8

            for pt in points {
                let dist = abs(yPulse - pt.y)
                if dist < 24 {
                    let act = Double(1 - dist / 24) * visibility
                    let haloRect = CGRect(x: pt.x - nodeRadius, y: pt.y - nodeRadius, width: nodeRadius * 2, height: nodeRadius * 2)
                    context.stroke(Path(ellipseIn: haloRect), with: .color(.white.opacity(0.45 * act)), lineWidth: 2.0)
                }
            }

            for i in 0..<(points.count - 1) {
                let yStart = points[i].y + nodeRadius
                let yEnd = points[i + 1].y - nodeRadius
                guard yEnd > yStart else { continue }

                let pStart = max(yStart, yPulse - tailLength)
                let pEnd = min(yEnd, yPulse + leadLength)
                guard pEnd > pStart else { continue }

                var seg = Path()
                seg.move(to: CGPoint(x: xCenter, y: pStart))
                seg.addLine(to: CGPoint(x: xCenter, y: pEnd))

                let gradient = Gradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white.opacity(0.45 * visibility), location: 0.50),
                    .init(color: .white.opacity(0.96 * visibility), location: 0.86),
                    .init(color: .clear, location: 1.0),
                ])
                context.stroke(
                    seg,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: xCenter, y: yPulse - tailLength),
                        endPoint: CGPoint(x: xCenter, y: yPulse + leadLength)
                    ),
                    lineWidth: 2.25
                )

                if yPulse >= yStart && yPulse <= yEnd {
                    let pipRect = CGRect(x: xCenter - 4, y: yPulse - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: pipRect), with: .color(.white.opacity(0.42 * visibility)))
                }
            }
        }
    }
}
