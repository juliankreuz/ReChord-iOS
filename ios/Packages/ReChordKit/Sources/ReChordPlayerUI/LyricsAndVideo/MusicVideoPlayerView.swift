// ReChordUI — Hardware-accelerated AVPlayerLayer view for Music Video & Canvas overlays.
// Supports aspect Fit/Fill toggle and reports first-frame readiness cleanly.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import SwiftUI

#if os(iOS)
import UIKit

/// Hardware-accelerated `AVPlayerLayer` wrapper displaying music video synced to audio playback.
public struct MusicVideoPlayerView: UIViewRepresentable {
    public let player: AVPlayer
    public var videoGravity: AVLayerVideoGravity
    public var onReadyForDisplayChange: ((Bool) -> Void)?

    public init(
        player: AVPlayer,
        videoGravity: AVLayerVideoGravity = .resizeAspect,
        onReadyForDisplayChange: ((Bool) -> Void)? = nil
    ) {
        self.player = player
        self.videoGravity = videoGravity
        self.onReadyForDisplayChange = onReadyForDisplayChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplayChange: onReadyForDisplayChange)
    }

    public func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = videoGravity
        view.playerLayer.player = player
        context.coordinator.observe(layer: view.playerLayer)
        return view
    }

    public func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        context.coordinator.onReadyForDisplayChange = onReadyForDisplayChange
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        context.coordinator.observe(layer: uiView.playerLayer)
    }

    public static func dismantleUIView(_ uiView: PlayerLayerUIView, coordinator: Coordinator) {
        coordinator.invalidate()
        uiView.playerLayer.player = nil
    }

    @MainActor
    public final class Coordinator: NSObject {
        var onReadyForDisplayChange: ((Bool) -> Void)?
        private weak var observedLayer: AVPlayerLayer?
        private var observation: NSKeyValueObservation?

        init(onReadyForDisplayChange: ((Bool) -> Void)?) {
            self.onReadyForDisplayChange = onReadyForDisplayChange
        }

        func observe(layer: AVPlayerLayer) {
            guard observedLayer !== layer else { return }
            invalidate()
            observedLayer = layer
            let initialReady = layer.isReadyForDisplay
            Task { @MainActor [weak self] in
                self?.onReadyForDisplayChange?(initialReady)
            }
            observation = Self.observeReadyForDisplay(on: layer) { [weak self] ready in
                guard let coordinator = self else { return }
                Task { @MainActor in
                    coordinator.onReadyForDisplayChange?(ready)
                }
            }
        }

        /// Registers `AVPlayerLayer.isReadyForDisplay` KVO strictly outside `@MainActor` isolation so
        /// AVFoundation/CoreAnimation background notifications never trigger Swift 6 queue assertions.
        nonisolated private static func observeReadyForDisplay(
            on layer: AVPlayerLayer,
            onChange: @escaping @Sendable (Bool) -> Void
        ) -> NSKeyValueObservation {
            layer.observe(\.isReadyForDisplay, options: [.new]) { observed, _ in
                onChange(observed.isReadyForDisplay)
            }
        }

        func invalidate() {
            observation?.invalidate()
            observation = nil
            observedLayer = nil
        }
    }

    public final class PlayerLayerUIView: UIView {
        public override class var layerClass: AnyClass { AVPlayerLayer.self }
        public var playerLayer: AVPlayerLayer { layer as? AVPlayerLayer ?? AVPlayerLayer() }
    }
}
#elseif os(macOS)
import AppKit
import ReChordDesignSystem

public struct MusicVideoPlayerView: NSViewRepresentable {
    public let player: AVPlayer
    public var videoGravity: AVLayerVideoGravity
    public var onReadyForDisplayChange: ((Bool) -> Void)?

    public init(
        player: AVPlayer,
        videoGravity: AVLayerVideoGravity = .resizeAspect,
        onReadyForDisplayChange: ((Bool) -> Void)? = nil
    ) {
        self.player = player
        self.videoGravity = videoGravity
        self.onReadyForDisplayChange = onReadyForDisplayChange
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = videoGravity
        view.layer = layer
        DispatchQueue.main.async { onReadyForDisplayChange?(true) }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let layer = nsView.layer as? AVPlayerLayer {
            layer.videoGravity = videoGravity
            layer.player = player
        }
    }
}
#endif
