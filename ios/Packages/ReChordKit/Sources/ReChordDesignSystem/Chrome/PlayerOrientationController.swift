// ReChordUI — Now Playing "Rotate player" orientation override
// (Android AppNowPlayingHost `playerOrientationOverride` + AlternateNowPlaying `rotatePill` parity).
// While a Vinyl / Poster / Tape Deck player is open, the rotate pill pins the screen to landscape or
// portrait; closing the player or switching back to the Default layout restores automatic rotation.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordSkinMath
#if os(iOS)
import UIKit
#endif

/// Holds the player's temporary orientation lock and asks the system to rotate.
/// The app delegate reads `supportedOrientations` from `application(_:supportedInterfaceOrientationsFor:)`.
@MainActor
public final class PlayerOrientationController {
    public static let shared = PlayerOrientationController()

    public typealias Override = PlayerOrientationOverride

    public private(set) var override: Override = .none

    private init() {}

    /// The rotate pill is offered on iPhone only; iPad windows are resizable so geometry requests are unreliable there.
    public static var isRotationAvailable: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    #if os(iOS)
    /// Orientation mask for the app delegate.
    public var supportedOrientations: UIInterfaceOrientationMask {
        switch override {
        case .none:
            return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        case .landscape:
            return .landscape
        case .portrait:
            return .portrait
        }
    }
    #endif

    /// Flips to the opposite of the orientation the player is currently shown in.
    public func toggle(currentlyLandscape: Bool) {
        let target = Override.toggled(currentlyLandscape: currentlyLandscape)
        apply(target, geometryRequest: target)
    }

    /// Restores automatic rotation (player closed or Default layout selected) and snaps back to
    /// the device's physical upright orientation so the app is never left stranded in landscape.
    public func reset() {
        #if os(iOS)
        let deviceIsLandscape = UIDevice.current.orientation.isLandscape
        #else
        let deviceIsLandscape = false
        #endif
        guard let restoreTarget = override.resetRestoreTarget(deviceIsLandscape: deviceIsLandscape) else {
            return
        }
        apply(.none, geometryRequest: restoreTarget)
    }

    private func apply(_ newValue: Override, geometryRequest: Override?) {
        override = newValue
        #if os(iOS)
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }

        // Ask every window's view-controller chain to re-query its supported orientations.
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }

        guard let geometryRequest else { return }
        let mask: UIInterfaceOrientationMask
        switch geometryRequest {
        case .landscape:
            mask = .landscape
        case .portrait:
            mask = .portrait
        case .none:
            return
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        #endif
    }
}
