// ReChordUI — Native AirPlay 2 / USB DAC / Bluetooth route picker, device output naming,
// and shared interactive ThinVolumeRow / SystemVolumeBridge.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVKit
import MediaPlayer
import Observation
import ReChordCore
import ReChordSkinMath
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Device Form Factor & Localized Output Naming ("This iPhone" / "This iPad")

public enum ReChordAudioOutputLabels {
    @MainActor
    public static var currentFormFactor: DeviceFormFactor {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
        #else
        return .mac
        #endif
    }

    @MainActor
    public static func displayName(routeKind: AudioRouteKind, rawPortName: String) -> String {
        let phoneLabel = ReChordL10n.string("this_iphone", fallback: "This iPhone")
        let padLabel = ReChordL10n.string("this_ipad", fallback: "This iPad")
        let wiredLabel = ReChordL10n.string("wired_headphones", fallback: "Wired headphones")
        let usbLabel = ReChordL10n.string("usb_audio", fallback: "USB Audio")
        let hdmiLabel = ReChordL10n.string("hdmi_output", fallback: "HDMI")
        return AudioOutputLabelFormatter.displayName(
            routeKind: routeKind,
            rawPortName: rawPortName,
            formFactor: currentFormFactor,
            phoneLabel: phoneLabel,
            padLabel: padLabel,
            macLabel: "This Mac",
            wiredLabel: wiredLabel,
            usbFallbackLabel: usbLabel,
            hdmiLabel: hdmiLabel
        )
    }

    @MainActor
    public static func systemIcon(for routeKind: AudioRouteKind, portName: String = "") -> String {
        switch routeKind {
        case .speaker:
            switch currentFormFactor {
            case .pad: return "ipad"
            case .mac: return "laptopcomputer"
            case .phone: return "iphone"
            }
        case .wiredHeadphones:
            return "headphones"
        case .usbDAC:
            return "cable.connector"
        case .bluetooth:
            let lower = portName.lowercased()
            if lower.contains("airpods") || lower.contains("buds") || lower.contains("pods") || lower.contains("ear") {
                return "airpodspro"
            }
            if lower.contains("car") || lower.contains("auto") {
                return "car.fill"
            }
            if lower.contains("speaker") || lower.contains("boom") || lower.contains("jbl") || lower.contains("sonos") || lower.contains("homepod") {
                return "hifispeaker.fill"
            }
            return "headphones"
        case .airPlay:
            return "airplayaudio"
        case .hdmi:
            return "tv"
        case .carAudio:
            return "car.fill"
        case .unknown:
            return "hifispeaker.fill"
        }
    }
}

// MARK: - Native AirPlay Route Picker & Full-Row Hit Overlay

#if os(iOS)
public struct AirPlayRoutePicker: UIViewRepresentable {
    public let tintColor: Color

    public init(tintColor: Color = .primary) {
        self.tintColor = tintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        let resolved = UIColor(tintColor)
        picker.tintColor = resolved
        picker.activeTintColor = resolved
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        let resolved = UIColor(tintColor)
        uiView.tintColor = resolved
        uiView.activeTintColor = resolved
    }
}

/// Transparent full-row `AVRoutePickerView` overlay so tapping anywhere on a custom-styled
/// AirPlay row opens Apple's native AirPlay / output picker without relying on private APIs.
public struct AirPlayRouteHitOverlay: UIViewRepresentable {
    public var onWillBeginPresenting: (@MainActor @Sendable () -> Void)?
    public var onDidEndPresenting: (@MainActor @Sendable () -> Void)?

    public init(
        onWillBeginPresenting: (@MainActor @Sendable () -> Void)? = nil,
        onDidEndPresenting: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.onWillBeginPresenting = onWillBeginPresenting
        self.onDidEndPresenting = onDidEndPresenting
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            onWillBeginPresenting: onWillBeginPresenting,
            onDidEndPresenting: onDidEndPresenting
        )
    }

    public func makeUIView(context: Context) -> FullAreaRoutePickerView {
        let picker = FullAreaRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.backgroundColor = .clear
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIView(_ uiView: FullAreaRoutePickerView, context: Context) {
        context.coordinator.onWillBeginPresenting = onWillBeginPresenting
        context.coordinator.onDidEndPresenting = onDidEndPresenting
    }

    public static func dismantleUIView(_ uiView: FullAreaRoutePickerView, coordinator: Coordinator) {
        uiView.delegate = nil
        coordinator.onWillBeginPresenting = nil
        coordinator.onDidEndPresenting = nil
    }

    public final class FullAreaRoutePickerView: AVRoutePickerView {
        public override func layoutSubviews() {
            super.layoutSubviews()
            for subview in subviews {
                subview.frame = bounds
                if let button = subview as? UIButton {
                    button.alpha = 0.02
                }
            }
        }
    }

    public final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onWillBeginPresenting: (@MainActor @Sendable () -> Void)?
        var onDidEndPresenting: (@MainActor @Sendable () -> Void)?

        init(
            onWillBeginPresenting: (@MainActor @Sendable () -> Void)?,
            onDidEndPresenting: (@MainActor @Sendable () -> Void)?
        ) {
            self.onWillBeginPresenting = onWillBeginPresenting
            self.onDidEndPresenting = onDidEndPresenting
        }

        public func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            let callback = onWillBeginPresenting
            Task { @MainActor in callback?() }
        }

        public func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            let callback = onDidEndPresenting
            Task { @MainActor in callback?() }
        }
    }
}
#else
public struct AirPlayRoutePicker: View {
    public let tintColor: Color

    public init(tintColor: Color = .primary) {
        self.tintColor = tintColor
    }

    public var body: some View {
        Image(systemName: "airplayaudio")
            .foregroundStyle(tintColor)
    }
}

public struct AirPlayRouteHitOverlay: View {
    public var onWillBeginPresenting: (@MainActor @Sendable () -> Void)?
    public var onDidEndPresenting: (@MainActor @Sendable () -> Void)?

    public init(
        onWillBeginPresenting: (@MainActor @Sendable () -> Void)? = nil,
        onDidEndPresenting: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.onWillBeginPresenting = onWillBeginPresenting
        self.onDidEndPresenting = onDidEndPresenting
    }

    public var body: some View {
        Color.clear
    }
}
#endif

// MARK: - Shared Interactive System Volume Controller & Slider (Android PlayerVolume + VolumeFollowsRoute Parity)

/// Single-source-of-truth bidirectional hardware ↔ software volume controller.
/// Mirrors Android `PlayerVolume` + `VolumeFollowsRoute`:
/// - Single global `AVAudioSession.outputVolume` KVO observer (survives sheets & rotations)
/// - Single offscreen window-hosted `MPVolumeView` (`alpha = 0.01`, never reparented per `ThinVolumeRow`)
/// - Route-change re-reads at `0ms`, `300ms`, and `1200ms` (Bluetooth/AirPlay gain settle)
/// - Foreground & media-services-reset recovery
/// - `350ms` post-drag settle window (`settleGraceSeconds`) preventing KVO echo snap-back
@MainActor
@Observable
public final class SystemVolumeController {
    public static let shared = SystemVolumeController()

    /// Post-drag settle grace period matching Android `VOLUME_SETTLE_MS`.
    public static let settleGraceSeconds: TimeInterval = 0.35

    /// Displayed normalized volume `[0, 1]` bound by every `ThinVolumeRow`.
    public private(set) var volume: Double = SystemVolumeController.readHardwareVolume()
    /// True when the most recent `volume` update came from hardware buttons / external route change
    /// (allowing smooth 220ms animation while keeping direct finger drags instantaneous).
    public private(set) var lastChangeWasExternal: Bool = false

    @ObservationIgnored private var isUserDragging: Bool = false
    @ObservationIgnored private var settleDeadline: Date = .distantPast
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var routeReReadTask: Task<Void, Never>?
    @ObservationIgnored private var lastWrittenVolume: Float = -1

    #if os(iOS)
    @ObservationIgnored private var kvoObservation: NSKeyValueObservation?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var resetObserver: NSObjectProtocol?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var volumeView: MPVolumeView?
    @ObservationIgnored private var mountedSliderCount: Int = 0
    #endif

    private init() {
        #if os(iOS)
        attachSessionObservers()
        #endif
    }

    private static func readHardwareVolume() -> Double {
        #if os(iOS)
        let raw = Double(AVAudioSession.sharedInstance().outputVolume)
        return raw.isFinite ? min(1, max(0, raw)) : 0.5
        #else
        return 0.75
        #endif
    }

    /// Refreshes volume from `AVAudioSession.outputVolume` (honoring active drag / settle window unless forced).
    public func refreshFromHardware(force: Bool = false) {
        let hw = Self.readHardwareVolume()
        if !force && (isUserDragging || Date() < settleDeadline) {
            return
        }
        lastWrittenVolume = Float(hw)
        if abs(volume - hw) > 0.0005 {
            lastChangeWasExternal = true
            volume = hw
        }
    }

    /// Marks the beginning of a user finger drag on a software volume slider.
    public func beginDrag() {
        isUserDragging = true
        lastWrittenVolume = -1
        settleTask?.cancel()
        settleTask = nil
    }

    /// Clears drag state safely if a SwiftUI DragGesture is cancelled without invoking `.onEnded`.
    public func cancelDragIfActive() {
        guard isUserDragging else { return }
        isUserDragging = false
        settleDeadline = Date().addingTimeInterval(Self.settleGraceSeconds)
        schedulePostSettleReconcile()
    }

    /// Applies a software slider drag or step-button write immediately to UI and hardware volume.
    public func setVolumeFromUser(_ next: Double, isStepAction: Bool = false) {
        let clamped = next.isFinite ? min(1, max(0, next)) : 0
        lastChangeWasExternal = isStepAction
        volume = clamped
        settleDeadline = Date().addingTimeInterval(Self.settleGraceSeconds)
        if isStepAction {
            lastWrittenVolume = -1
        }
        writeHardwareVolume(Float(clamped))
        if isStepAction {
            schedulePostSettleReconcile()
        }
    }

    /// Ends a user drag gesture and schedules post-settle reconciliation with hardware volume.
    public func endDrag(finalValue: Double) {
        let clamped = finalValue.isFinite ? min(1, max(0, finalValue)) : 0
        lastChangeWasExternal = false
        volume = clamped
        isUserDragging = false
        settleDeadline = Date().addingTimeInterval(Self.settleGraceSeconds)
        writeHardwareVolume(Float(clamped))
        schedulePostSettleReconcile()
    }

    private func schedulePostSettleReconcile() {
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.settleGraceSeconds * 1000) + 20))
            guard let self, !Task.isCancelled, !self.isUserDragging else { return }
            self.refreshFromHardware(force: true)
        }
    }

    #if os(iOS)
    /// Registers a visible in-app volume slider so hardware writes work while suppressing duplicate HUDs only while mounted.
    public func registerVisibleSlider() {
        mountedSliderCount += 1
        ensureVolumeViewHosted()
        volumeView?.isHidden = false
    }

    /// Unregisters a visible in-app volume slider; hides the offscreen `MPVolumeView` when none are mounted so iOS's native volume HUD works elsewhere.
    public func unregisterVisibleSlider() {
        mountedSliderCount = max(0, mountedSliderCount - 1)
        if mountedSliderCount == 0 {
            volumeView?.isHidden = true
        }
    }

    /// Registers `AVAudioSession.outputVolume` KVO strictly outside `@MainActor` isolation so CoreAudio
    /// background thread notifications never trigger Swift 6 executor assertions on physical devices.
    nonisolated private static func observeOutputVolume(
        on session: AVAudioSession,
        onChange: @escaping @Sendable (Double) -> Void
    ) -> NSKeyValueObservation {
        session.observe(\.outputVolume, options: [.initial, .new]) { audioSession, _ in
            onChange(Double(audioSession.outputVolume))
        }
    }

    private func attachSessionObservers() {
        kvoObservation?.invalidate()
        let session = AVAudioSession.sharedInstance()
        kvoObservation = Self.observeOutputVolume(on: session) { [weak self] hw in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isUserDragging, Date() >= self.settleDeadline else { return }
                let clamped = hw.isFinite ? min(1, max(0, hw)) : 0
                self.lastWrittenVolume = Float(clamped)
                if abs(self.volume - clamped) > 0.0005 {
                    self.lastChangeWasExternal = true
                    self.volume = clamped
                }
            }
        }

        let center = NotificationCenter.default
        if routeObserver == nil {
            routeObserver = center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleRouteChangeReReads()
                }
            }
        }
        if resetObserver == nil {
            resetObserver = center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.attachSessionObservers()
                    self.refreshFromHardware(force: true)
                }
            }
        }
        if activeObserver == nil {
            activeObserver = center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.mountedSliderCount > 0 {
                        self.ensureVolumeViewHosted()
                        self.volumeView?.isHidden = false
                    } else {
                        self.volumeView?.isHidden = true
                    }
                    self.refreshFromHardware(force: true)
                }
            }
        }
    }

    /// Mirrors Android `VolumeFollowsRoute`: re-reads volume at 0ms, 300ms, and 1200ms after route changes.
    private func scheduleRouteChangeReReads() {
        routeReReadTask?.cancel()
        refreshFromHardware(force: true)
        routeReReadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.refreshFromHardware(force: true)
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self.refreshFromHardware(force: true)
        }
    }

    /// Attaches a single offscreen `MPVolumeView` once to the active window so its internal `UISlider`
    /// stays laid out (`alpha = 0.01`) and is never detached/reparented across SwiftUI view transitions.
    private func ensureVolumeViewHosted() {
        let view: MPVolumeView
        if let existing = volumeView {
            view = existing
        } else {
            let created = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 100, height: 40))
            created.alpha = 0.01
            created.isHidden = (mountedSliderCount == 0)
            created.isUserInteractionEnabled = false
            created.clipsToBounds = true
            volumeView = created
            view = created
        }

        guard view.window == nil else { return }
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
        if let window = keyWindow {
            window.addSubview(view)
            view.layoutIfNeeded()
        }
    }

    private static func findSlider(in root: UIView) -> UISlider? {
        if let slider = root as? UISlider {
            return slider
        }
        for subview in root.subviews {
            if let found = findSlider(in: subview) {
                return found
            }
        }
        return nil
    }
    #endif

    private func writeHardwareVolume(_ value: Float) {
        #if os(iOS)
        let clamped = value.isFinite ? min(1, max(0, value)) : 0
        if abs(clamped - lastWrittenVolume) < 0.002 && clamped > 0.001 && clamped < 0.999 {
            return
        }
        lastWrittenVolume = clamped
        ensureVolumeViewHosted()
        guard let view = volumeView else { return }
        if let slider = Self.findSlider(in: view) {
            slider.setValue(clamped, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        #endif
    }
}

public struct ThinVolumeRow: View {
    public let hapticEnabled: Bool
    public var showTrailingSpeaker: Bool = true

    public init(hapticEnabled: Bool, showTrailingSpeaker: Bool = true) {
        self.hapticEnabled = hapticEnabled
        self.showTrailingSpeaker = showTrailingSpeaker
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isGestureActive = false
    @State private var controller = SystemVolumeController.shared
    @State private var volumeGestureToken = UUID()
    @State private var isDragging = false
    @State private var dragLevel: Double = 0
    @State private var lastDragTranslationX: CGFloat = 0
    @State private var rejectedAsVertical = false

    private var displayedVolume: Double {
        let v = controller.volume
        return v.isFinite ? min(1, max(0, v)) : 0
    }

    private func resetDragState(commit: Bool) {
        let wasDragging = isDragging
        let finalLevel = dragLevel
        isDragging = false
        rejectedAsVertical = false
        lastDragTranslationX = 0
        sheetGestureState?.setChildGestureActive(false, token: volumeGestureToken)
        if wasDragging {
            if commit {
                controller.endDrag(finalValue: finalLevel)
            } else {
                controller.cancelDragIfActive()
            }
        }
    }

    public var body: some View {
        HStack(spacing: 4) {
            Button {
                ReChordHaptics.tap(enabled: hapticEnabled)
                controller.setVolumeFromUser(displayedVolume - 0.10, isStepAction: true)
            } label: {
                Image(systemName: displayedVolume <= 0.01 ? "speaker.slash.fill" : (showTrailingSpeaker ? "speaker.fill" : "speaker.wave.2.fill"))
                    .font(.system(size: showTrailingSpeaker ? 13 : 16))
                    .foregroundStyle(.white.opacity(0.60))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decrease Volume")

            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                let clampedVolume = displayedVolume
                let fillAnimation: Animation? = (!isDragging && controller.lastChangeWasExternal && !reduceMotion)
                    ? .easeOut(duration: 0.22)
                    : nil
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.20))
                        .frame(height: trackHeight)
                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 0.96 : 0.82))
                        .frame(width: max(trackHeight, geo.size.width * clampedVolume), height: trackHeight)
                        .animation(fillAnimation, value: clampedVolume)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                // Relative horizontal drag only: stray taps and vertical swipes never jump volume.
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .updating($isGestureActive) { _, active, _ in
                            active = true
                        }
                        .onChanged { value in
                            guard sheetGestureState?.isSheetDragging != true else {
                                resetDragState(commit: false)
                                return
                            }
                            if !isDragging {
                                if rejectedAsVertical { return }
                                let dx = Double(value.translation.width)
                                let dy = Double(value.translation.height)
                                if abs(dy) >= DragOnlyVolumeMath.defaultHorizontalSlop && abs(dy) >= abs(dx) {
                                    rejectedAsVertical = true
                                    return
                                }
                                guard DragOnlyVolumeMath.shouldEngageHorizontalDrag(
                                    translationX: dx,
                                    translationY: dy
                                ) else {
                                    return
                                }
                                isDragging = true
                                dragLevel = displayedVolume
                                lastDragTranslationX = value.translation.width
                                sheetGestureState?.setChildGestureActive(true, token: volumeGestureToken)
                                ReChordHaptics.tap(enabled: hapticEnabled)
                                controller.beginDrag()
                                return
                            }
                            let deltaX = value.translation.width - lastDragTranslationX
                            lastDragTranslationX = value.translation.width
                            dragLevel = DragOnlyVolumeMath.stepRelativeSlider(
                                current: dragLevel,
                                dragDeltaPx: Double(deltaX),
                                widthPx: Double(geo.size.width),
                                isRTL: layoutDirection == .rightToLeft
                            )
                            controller.setVolumeFromUser(dragLevel)
                        }
                        .onEnded { _ in
                            let shouldCommit = isDragging && sheetGestureState?.isSheetDragging != true
                            resetDragState(commit: shouldCommit)
                        }
                )
                // SwiftUI DragGesture skips `.onEnded` when cancelled by a parent sheet drag or
                // system interruption; `@GestureState` automatically resets to `false`.
                .onChange(of: isGestureActive) { _, active in
                    if !active && (isDragging || rejectedAsVertical) {
                        resetDragState(commit: false)
                    }
                }
                .onDisappear {
                    resetDragState(commit: false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ReChordL10n.string("volume", fallback: "Volume"))
            .accessibilityValue("\(Int((displayedVolume * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    controller.setVolumeFromUser(displayedVolume + 0.05, isStepAction: true)
                case .decrement:
                    controller.setVolumeFromUser(displayedVolume - 0.05, isStepAction: true)
                @unknown default:
                    break
                }
            }

            if showTrailingSpeaker {
                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    controller.setVolumeFromUser(displayedVolume + 0.10, isStepAction: true)
                } label: {
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.60))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Increase Volume")
            }
        }
        .padding(.vertical, -8)
        .onAppear {
            #if os(iOS)
            controller.registerVisibleSlider()
            #endif
            controller.refreshFromHardware()
        }
        .onDisappear {
            #if os(iOS)
            controller.unregisterVisibleSlider()
            #endif
        }
    }
}
