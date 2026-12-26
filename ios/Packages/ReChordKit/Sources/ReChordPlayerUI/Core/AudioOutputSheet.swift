// ReChordUI — Audio Output frosted bottom flyout drawer matching Android `AudioOutputSheet.kt`
// and `PlayerDrawer.kt`. Replaces Google Cast with native iOS AirPlay (`AVRoutePickerView`),
// uses device-aware "This iPhone" / "This iPad" naming, system volume slider, Listen Together,
// and direct handoff to the centered Audio Pipeline pop-up card.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

/// Dark frosted bottom drawer presented when tapping the AirPlay / Audio Output button
/// in `NowPlayingView`'s bottom dock.
public struct AudioOutputDrawerOverlay: View {
    public let player: ReChordPlayerEngine
    public let listenTogether: ListenTogetherStore?
    public let reduceMotion: Bool
    public let reduceDynamicBlur: Bool
    public let onOpenListenTogether: (() -> Void)?
    public let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @State private var appeared = false
    @State private var isDismissing = false
    @GestureState private var isDrawerDragAlive = false
    @State private var drawerDragAxis: NowPlayingSheetDragAxis = .undecided
    @State private var dragOffset: CGFloat = 0
    @State private var isScrollAtTop = true
    @State private var headerMaxY: CGFloat = 0

    public init(
        player: ReChordPlayerEngine,
        listenTogether: ListenTogetherStore? = nil,
        reduceMotion: Bool = false,
        reduceDynamicBlur: Bool = false,
        onOpenListenTogether: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.player = player
        self.listenTogether = listenTogether
        self.reduceMotion = reduceMotion
        self.reduceDynamicBlur = reduceDynamicBlur
        self.onOpenListenTogether = onOpenListenTogether
        self.onDismiss = onDismiss
    }

    private var effectiveReduceMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    private var route: AudioRouteSnapshot {
        player.currentRouteSnapshot
    }

    private var activeDeviceName: String {
        ReChordAudioOutputLabels.displayName(
            routeKind: route.routeKind,
            rawPortName: route.portName
        )
    }

    private var activeDeviceIcon: String {
        ReChordAudioOutputLabels.systemIcon(
            for: route.routeKind,
            portName: route.portName
        )
    }

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var isInParty: Bool {
        listenTogether?.inParty ?? player.isInListenTogetherParty
    }

    private var listenTogetherSubtitle: String {
        if isInParty {
            if let store = listenTogether, !store.party.roomCode.isEmpty {
                let count = max(1, store.partyMembers.count)
                let label = ReChordL10n.format(
                    "listen_together_in_party",
                    fallback: "In a party · %@",
                    store.party.roomCode
                )
                return "\(label) (\(count))"
            }
            return ReChordL10n.format("listen_together_in_party", fallback: "In a party · %@", "Live")
        }
        return ReChordL10n.string("listen_together_subtitle", fallback: "Share a code and play the same music, in time")
    }

    public var body: some View {
        GeometryReader { geo in
            let maxDrawerWidth = min(geo.size.width, 520)
            let maxDrawerHeight = max(240, geo.size.height - geo.safeAreaInsets.top - 24)
            let liveScrimOpacity = appeared
                ? GestureNavigationMath.scrimOpacity(
                    baseOpacity: 0.45,
                    offset: Double(dragOffset),
                    travel: 280.0
                )
                : 0.0

            ZStack(alignment: .bottom) {
                // Scrim backdrop
                Color.black.opacity(liveScrimOpacity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissAnimated()
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Dismiss Audio Output")

                // Bottom frosted drawer panel
                drawerContent(bottomSafeInset: geo.safeAreaInsets.bottom, maxHeight: maxDrawerHeight)
                    .frame(width: maxDrawerWidth)
                    .offset(y: appeared ? max(0, dragOffset) : 420)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: CGFloat(GestureNavigationMath.verticalDismissTouchSlop), coordinateSpace: .global)
                            .updating($isDrawerDragAlive) { _, alive, _ in
                                alive = true
                            }
                            .onChanged { value in
                                guard !isDismissing else { return }
                                if drawerDragAxis == .undecided {
                                    let startedOnHeader = headerMaxY > 0 && value.startLocation.y <= headerMaxY
                                    let canDismissFromBody = isScrollAtTop && sheetGestureState?.hasActiveChildGesture != true
                                    guard startedOnHeader || canDismissFromBody else {
                                        drawerDragAxis = .rejected
                                        return
                                    }
                                    let resolved = GestureNavigationMath.resolveVerticalDismissAxis(
                                        dx: Double(value.translation.width),
                                        dy: Double(value.translation.height)
                                    )
                                    guard resolved != .undecided else { return }
                                    drawerDragAxis = resolved
                                }
                                guard drawerDragAxis == .dismiss else { return }
                                if sheetGestureState?.hasActiveChildGesture == true {
                                    drawerDragAxis = .rejected
                                    resetDrawerDragOffset()
                                    return
                                }
                                dragOffset = max(0, value.translation.height)
                            }
                            .onEnded { value in
                                let latched = drawerDragAxis
                                drawerDragAxis = .undecided
                                guard !isDismissing else { return }
                                guard latched == .dismiss else {
                                    resetDrawerDragOffset()
                                    return
                                }
                                if GestureNavigationMath.shouldCommitVerticalDismiss(
                                    offsetY: max(0, Double(value.translation.height)),
                                    velocityY: Double(value.velocity.height),
                                    distanceThreshold: 88.0,
                                    velocityThreshold: 480.0
                                ) {
                                    dismissAnimated()
                                } else {
                                    resetDrawerDragOffset()
                                }
                            }
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onChange(of: isDrawerDragAlive) { _, alive in
            if !alive && !isDismissing && (drawerDragAxis != .undecided || dragOffset != 0) {
                drawerDragAxis = .undecided
                resetDrawerDragOffset()
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            dismissAnimated()
        }
        .onAppear {
            player.updateActiveRouteSnapshot()
            if effectiveReduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
    }

    @ViewBuilder
    private func drawerContent(bottomSafeInset: CGFloat, maxHeight: CGFloat) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 28,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 28,
            style: .continuous
        )

        VStack(alignment: .leading, spacing: 0) {
            // Top handle bar (36 × 4 pt capsule matching Android PlayerDrawer.kt) + title header
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.28))
                        .frame(width: 36, height: 4)
                    Spacer()
                }
                .padding(.top, 10)
                .padding(.bottom, 14)

                // Title header
                Text(ReChordL10n.string("audio_output", fallback: "Audio output"))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .global).maxY
            } action: { newMaxY in
                if abs(newMaxY - headerMaxY) > 1 {
                    headerMaxY = newMaxY
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    // 1. Active Output Device ("This iPhone" / "This iPad" or connected device)
                    activeOutputRow

                    // 2. AirPlay row (replaces Cast on Android; opens native AVRoutePickerView)
                    airPlayRow

                    // 3. Listen Together row (when online mode & wired)
                    if !isLocalOnly, let onOpenListenTogether {
                        listenTogetherRow(action: onOpenListenTogether)
                    }

                    // 4. Spatial Audio toggle row (Android AudioOutputSheet parity)
                    spatialAudioRow

                    // 5. Volume control card
                    volumeCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, max(20, bottomSafeInset + 14))
            }
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top <= 1.0
            } action: { _, isAtTop in
                if isScrollAtTop != isAtTop {
                    isScrollAtTop = isAtTop
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if reduceDynamicBlur {
                shape.fill(Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0))
            } else if #available(iOS 26.0, macOS 26.0, *) {
                shape
                    .fill(Color(red: 0x18 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0).opacity(0.84))
                    .background(.ultraThinMaterial, in: shape)
            } else {
                shape
                    .fill(Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0).opacity(0.88))
                    .background(.ultraThinMaterial, in: shape)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(.white.opacity(0.11), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.48), radius: 28, y: -6)
    }

    private var activeOutputRow: some View {
        let baseSubtitle = ReChordL10n.string("audio_output_playing", fallback: "Playing here")
        let subtitle: String = {
            if let spatialLabel = player.activeSystemSpatialLabel {
                return "\(baseSubtitle) · \(spatialLabel)"
            }
            return baseSubtitle
        }()
        return HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.16))
                    .frame(width: 38, height: 38)
                Image(systemName: activeDeviceIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(activeDeviceName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "checkmark")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.15), lineWidth: 0.75)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(activeDeviceName), \(subtitle)")
    }

    private var airPlayRow: some View {
        let isAirPlayActive = route.routeKind == .airPlay
        let subtitle: String = {
            if isAirPlayActive {
                let clean = route.portName.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty
                    ? ReChordL10n.string("audio_output_playing", fallback: "Playing here")
                    : clean
            }
            return ReChordL10n.string("airplay_row_subtitle", fallback: "Stream to AirPlay & Bluetooth devices")
        }()

        return HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(.white.opacity(isAirPlayActive ? 0.16 : 0.08))
                    .frame(width: 38, height: 38)
                Image(systemName: "airplayaudio")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(isAirPlayActive ? 1.0 : 0.88))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(ReChordL10n.string("airplay", fallback: "AirPlay"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.42))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.065))
        )
        .overlay {
            AirPlayRouteHitOverlay(
                onWillBeginPresenting: {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                },
                onDidEndPresenting: {
                    player.updateActiveRouteSnapshot()
                }
            )
            .accessibilityLabel(ReChordL10n.string("airplay", fallback: "AirPlay"))
            .accessibilityHint(subtitle)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func listenTogetherRow(action: @escaping () -> Void) -> some View {
        Button {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            dismissAnimated {
                action()
            }
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(isInParty ? 0.16 : 0.08))
                        .frame(width: 38, height: 38)
                    Image(systemName: "person.2.wave.2")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(isInParty ? 1.0 : 0.88))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(ReChordL10n.string("listen_together", fallback: "Listen Together"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(listenTogetherSubtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if isInParty {
                    Circle()
                        .fill(ReChordPalette.verifiedGreen)
                        .frame(width: 8, height: 8)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.42))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(0.065))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var spatialAudioRow: some View {
        let purePathBypassed = player.isEffectivePurePathActive
        let atmosPaused = !purePathBypassed && player.activeFormat.isSpatialDolbyAtmos
        let isOn = !purePathBypassed && player.settings.spatialAudio
        let isHighlighted = player.isSpatialAudioEffectActive || player.isAppleSpatialAudioActive
        let subtitle: String = {
            if purePathBypassed {
                return ReChordL10n.string(
                    "bit_perfect_bypassed_footer",
                    fallback: "Bypassed while Pure Path is active"
                )
            }
            if atmosPaused {
                return ReChordL10n.string(
                    "spatial_audio_atmos_subtitle",
                    fallback: "Paused while playing native Dolby Atmos"
                )
            }
            if isOn {
                return ReChordL10n.string(
                    "spatial_audio_on_subtitle",
                    fallback: "Wider stereo soundstage"
                )
            }
            return ReChordL10n.string(
                "spatial_audio_subtitle",
                fallback: "Widen stereo soundstage"
            )
        }()

        return HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(.white.opacity(isHighlighted ? 0.16 : 0.08))
                    .frame(width: 38, height: 38)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(isHighlighted ? 1.0 : 0.88))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(ReChordL10n.string("spatial_audio", fallback: "Spatial audio"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Toggle(
                ReChordL10n.string("spatial_audio", fallback: "Spatial audio"),
                isOn: Binding(
                    get: { isOn },
                    set: { newValue in
                        guard !player.isEffectivePurePathActive else { return }
                        ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                        player.settings.spatialAudio = newValue
                        player.syncDspSettings()
                    }
                )
            )
            .labelsHidden()
            .tint(Color(white: 0.45))
            .disabled(purePathBypassed)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .opacity(purePathBypassed ? 0.45 : 1.0)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var volumeCard: some View {
        ThinVolumeRow(
            hapticEnabled: player.settings.hapticFeedback,
            showTrailingSpeaker: true
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func resetDrawerDragOffset() {
        guard dragOffset != 0 else { return }
        if effectiveReduceMotion {
            dragOffset = 0
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                dragOffset = 0
            }
        }
    }

    private func dismissAnimated(_ after: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        if effectiveReduceMotion {
            onDismiss()
            after?()
            return
        }
        withAnimation(.easeIn(duration: 0.18)) {
            appeared = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            onDismiss()
            after?()
        }
    }
}
