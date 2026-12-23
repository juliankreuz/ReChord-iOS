// ReChordUI — Native AirPlay 2 / USB DAC / Bluetooth route picker, device output naming,
// and shared interactive ThinVolumeRow / SystemVolumeBridge.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVKit
import MediaPlayer
import ReChordCore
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

// MARK: - Shared Interactive System Volume Slider (Now Playing & Audio Output Flyout)

struct ThinVolumeRow: View {
    let hapticEnabled: Bool
    var showTrailingSpeaker: Bool = true
    @State private var volume: Double = Self.readSystemVolume()
    @GestureState private var isDragging = false

    private static func readSystemVolume() -> Double {
        #if os(iOS)
        Double(AVAudioSession.sharedInstance().outputVolume)
        #else
        0.75
        #endif
    }

    #if os(iOS)
    private final class VolumeObservationBox: @unchecked Sendable {
        let token: NSKeyValueObservation
        init(_ token: NSKeyValueObservation) {
            self.token = token
        }
        func invalidate() {
            token.invalidate()
        }
    }

    private static func systemVolumeStream() -> AsyncStream<Double> {
        AsyncStream { continuation in
            let session = AVAudioSession.sharedInstance()
            let token = session.observe(\.outputVolume, options: [.initial, .new]) { audioSession, _ in
                continuation.yield(Double(audioSession.outputVolume))
            }
            let box = VolumeObservationBox(token)
            continuation.onTermination = { _ in
                box.invalidate()
            }
        }
    }
    #endif

    private func applyVolume(_ next: Double) {
        let clamped = next.isFinite ? min(1, max(0, next)) : 0
        volume = clamped
        SystemVolumeBridge.shared.setVolume(Float(clamped))
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                ReChordHaptics.tap(enabled: hapticEnabled)
                applyVolume(volume - 0.10)
            } label: {
                Image(systemName: volume <= 0.01 ? "speaker.slash.fill" : (showTrailingSpeaker ? "speaker.fill" : "speaker.wave.2.fill"))
                    .font(.system(size: showTrailingSpeaker ? 13 : 16))
                    .foregroundStyle(.white.opacity(0.60))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decrease Volume")

            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                let clampedVolume = volume.isFinite ? min(1, max(0, volume)) : 0
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.20))
                        .frame(height: trackHeight)
                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 0.96 : 0.82))
                        .frame(width: max(trackHeight, geo.size.width * clampedVolume), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in
                            if !state {
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                            state = true
                        }
                        .onChanged { value in
                            let next = Double(value.location.x / max(1, geo.size.width))
                            applyVolume(next)
                        }
                        .onEnded { value in
                            let next = Double(value.location.x / max(1, geo.size.width))
                            applyVolume(next)
                        }
                )
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ReChordL10n.string("volume", fallback: "Volume"))
            .accessibilityValue("\(Int(((volume.isFinite ? min(1, max(0, volume)) : 0) * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    applyVolume(volume + 0.05)
                case .decrement:
                    applyVolume(volume - 0.05)
                @unknown default:
                    break
                }
            }

            if showTrailingSpeaker {
                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    applyVolume(volume + 0.10)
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
        .background {
            #if os(iOS)
            HiddenSystemVolumeHost()
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
            #endif
        }
        #if os(iOS)
        .task {
            for await nextVolume in Self.systemVolumeStream() {
                if !isDragging {
                    volume = nextVolume
                }
            }
        }
        #else
        .onAppear {
            volume = Self.readSystemVolume()
        }
        #endif
    }
}

#if os(iOS)
private struct HiddenSystemVolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        SystemVolumeBridge.shared.volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif

@MainActor
final class SystemVolumeBridge {
    static let shared = SystemVolumeBridge()

    #if os(iOS)
    fileprivate lazy var volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.alpha = 0.001
        return view
    }()
    #endif

    func setVolume(_ value: Float) {
        #if os(iOS)
        let clamped = value.isFinite ? min(1, max(0, value)) : 0
        if let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        }
        #endif
    }
}
