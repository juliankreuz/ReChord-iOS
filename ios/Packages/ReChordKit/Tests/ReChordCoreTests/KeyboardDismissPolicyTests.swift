// ReChordCoreTests — Unit tests for pure tap-outside-text-input keyboard dismissal policy.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordSkinMath
import Testing

@Suite("KeyboardDismissPolicy")
struct KeyboardDismissPolicyTests {
    @Test("Never dismisses when no editing session is active (protects non-editing gestures)")
    func inertWhenNotEditing() {
        #expect(!KeyboardDismissPolicy.shouldDismiss(
            isEditingSessionActive: false,
            isTouchInsideTextInput: false,
            isTouchInsideWebView: false,
            isTouchInsideKeepOpenRegion: false
        ))
    }

    @Test("Dismisses when editing is active and tap lands outside text inputs, WebViews, and keep-open regions")
    func dismissesOnTapOutside() {
        #expect(KeyboardDismissPolicy.shouldDismiss(
            isEditingSessionActive: true,
            isTouchInsideTextInput: false,
            isTouchInsideWebView: false,
            isTouchInsideKeepOpenRegion: false
        ))
    }

    @Test("Does not dismiss when tap lands inside a text input, WebView, or keep-open container")
    func keepsKeyboardOpenForExcludedTargets() {
        #expect(!KeyboardDismissPolicy.shouldDismiss(
            isEditingSessionActive: true,
            isTouchInsideTextInput: true,
            isTouchInsideWebView: false,
            isTouchInsideKeepOpenRegion: false
        ))
        #expect(!KeyboardDismissPolicy.shouldDismiss(
            isEditingSessionActive: true,
            isTouchInsideTextInput: false,
            isTouchInsideWebView: true,
            isTouchInsideKeepOpenRegion: false
        ))
        #expect(!KeyboardDismissPolicy.shouldDismiss(
            isEditingSessionActive: true,
            isTouchInsideTextInput: false,
            isTouchInsideWebView: false,
            isTouchInsideKeepOpenRegion: true
        ))
    }

    @Test("Identifies WebKit view class names without matching unrelated UIKit views")
    func webKitClassNameDetection() {
        #expect(KeyboardDismissPolicy.isWebKitClassName("WKWebView"))
        #expect(KeyboardDismissPolicy.isWebKitClassName("WKContentView"))
        #expect(KeyboardDismissPolicy.isWebKitClassName("_TtGC7SwiftUI14_UIHostingViewVS_15WKWebViewWrapper_"))
        #expect(!KeyboardDismissPolicy.isWebKitClassName("UIView"))
        #expect(!KeyboardDismissPolicy.isWebKitClassName("UITextField"))
        #expect(!KeyboardDismissPolicy.isWebKitClassName("SwiftUI.UIKitButton"))
    }
}
