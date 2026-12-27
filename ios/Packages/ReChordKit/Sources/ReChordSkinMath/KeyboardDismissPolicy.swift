// ReChordSkinMath — Pure decision rules for app-wide tap-outside-text-input keyboard dismissal.
// Zero UIKit/SwiftUI dependencies so every exclusion invariant is unit-tested in ReChordCoreTests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Pure hit-test policy deciding whether a tap should dismiss the active keyboard / text input session.
public enum KeyboardDismissPolicy: Sendable {
    /// Returns `true` only when a keyboard or text-input editing session is active and the tap
    /// landed outside native text inputs, embedded WebViews, and composite input keep-open regions.
    public static func shouldDismiss(
        isEditingSessionActive: Bool,
        isTouchInsideTextInput: Bool,
        isTouchInsideWebView: Bool,
        isTouchInsideKeepOpenRegion: Bool
    ) -> Bool {
        guard isEditingSessionActive else { return false }
        if isTouchInsideTextInput || isTouchInsideWebView || isTouchInsideKeepOpenRegion {
            return false
        }
        return true
    }

    /// Identifies WebKit view class names so embedded web sign-in sheets manage their own DOM focus
    /// without requiring `ReChordDesignSystem` to link `WebKit`.
    public static func isWebKitClassName(_ className: String) -> Bool {
        className.contains("WKWebView") || className.contains("WKContentView")
    }
}
