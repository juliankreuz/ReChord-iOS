// ReChordDesignSystem — App-wide tap-outside-text-input keyboard dismissal for iOS.
// Attaches a single non-blocking `UITapGestureRecognizer` to the scene's `UIWindow` so taps
// outside any text field across root tabs, NavigationStacks, and presented sheets dismiss the
// keyboard without delaying buttons, rows, scrolls, or non-editing gestures.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordSkinMath
import SwiftUI
#if os(iOS)
import UIKit
#endif

public extension View {
    /// Dismisses the active keyboard / text input session whenever the user taps outside a text
    /// input area anywhere in the current scene's window (including presented sheets and covers).
    func rechordDismissKeyboardOnTapOutside() -> some View {
        #if os(iOS)
        background(
            ReChordWindowKeyboardDismissBridge()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        #else
        self
        #endif
    }

    /// Marks a composite text-input container (such as a search pill with a trailing clear button,
    /// a multi-box code input, or a password row with a visibility eye toggle) so tapping controls
    /// inside its bounds does not prematurely dismiss the keyboard.
    func rechordKeepKeyboardOnTap() -> some View {
        #if os(iOS)
        background(
            ReChordKeyboardKeepOpenMarker()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        #else
        self
        #endif
    }
}

#if os(iOS)
@MainActor
private final class ReChordKeyboardKeepOpenRegistry {
    static let shared = ReChordKeyboardKeepOpenRegistry()

    private struct Entry {
        weak var view: UIView?
    }

    private var entries: [Entry] = []

    func register(_ view: UIView) {
        prune()
        guard !entries.contains(where: { $0.view === view }) else { return }
        entries.append(Entry(view: view))
    }

    func unregister(_ view: UIView) {
        entries.removeAll { $0.view == nil || $0.view === view }
    }

    func contains(touch: UITouch, in window: UIWindow) -> Bool {
        prune()
        guard let touchView = touch.view else { return false }
        for entry in entries {
            guard let marker = entry.view,
                  marker.window === window,
                  !marker.isHidden,
                  marker.alpha > 0.01,
                  !marker.bounds.isEmpty else {
                continue
            }
            // Ensure the marker belongs to the same active view-controller hierarchy as the touch
            // so a covered tab's search bar behind a presented sheet or pushed page never matches.
            guard let markerVC = Self.nearestViewController(for: marker),
                  touchView.isDescendant(of: markerVC.view) else {
                continue
            }
            let localPoint = touch.location(in: marker)
            if marker.bounds.contains(localPoint) {
                return true
            }
        }
        return false
    }

    private func prune() {
        entries.removeAll { $0.view == nil }
    }

    private static func nearestViewController(for view: UIView) -> UIViewController? {
        var responder: UIResponder? = view.next
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return nil
    }
}

private struct ReChordKeyboardKeepOpenMarker: UIViewRepresentable {
    final class MarkerView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                ReChordKeyboardKeepOpenRegistry.shared.register(self)
            } else {
                ReChordKeyboardKeepOpenRegistry.shared.unregister(self)
            }
        }
    }

    func makeUIView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: MarkerView, context: Context) {
        if uiView.window != nil {
            ReChordKeyboardKeepOpenRegistry.shared.register(uiView)
        }
    }

    static func dismantleUIView(_ uiView: MarkerView, coordinator: ()) {
        ReChordKeyboardKeepOpenRegistry.shared.unregister(uiView)
    }
}

private struct ReChordWindowKeyboardDismissBridge: UIViewRepresentable {
    final class BridgeView: UIView {
        var onWindowChanged: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?(window)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        context.coordinator.attach(to: uiView.window)
    }

    static func dismantleUIView(_ uiView: BridgeView, coordinator: Coordinator) {
        uiView.onWindowChanged = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var observedWindow: UIWindow?
        private var tapRecognizer: UITapGestureRecognizer?
        private var isKeyboardVisible = false
        private weak var activeTextInput: UIResponder?
        private var observersRegistered = false

        func attach(to window: UIWindow?) {
            registerObserversIfNeeded()
            guard observedWindow !== window else { return }
            detachRecognizer()
            guard let window else { return }

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleWindowTap))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            observedWindow = window
            tapRecognizer = tap
        }

        func detach() {
            detachRecognizer()
            unregisterObservers()
            isKeyboardVisible = false
            activeTextInput = nil
        }

        private func detachRecognizer() {
            if let tap = tapRecognizer, let window = observedWindow {
                window.removeGestureRecognizer(tap)
            }
            tapRecognizer = nil
            observedWindow = nil
        }

        private func registerObserversIfNeeded() {
            guard !observersRegistered else { return }
            observersRegistered = true
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(handleKeyboardWillShow),
                name: UIResponder.keyboardWillShowNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleKeyboardDidHide),
                name: UIResponder.keyboardDidHideNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleTextDidBeginEditing(_:)),
                name: UITextField.textDidBeginEditingNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleTextDidEndEditing(_:)),
                name: UITextField.textDidEndEditingNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleTextDidBeginEditing(_:)),
                name: UITextView.textDidBeginEditingNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleTextDidEndEditing(_:)),
                name: UITextView.textDidEndEditingNotification,
                object: nil
            )
        }

        private func unregisterObservers() {
            guard observersRegistered else { return }
            observersRegistered = false
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func handleKeyboardWillShow() {
            isKeyboardVisible = true
        }

        @objc private func handleKeyboardDidHide() {
            isKeyboardVisible = false
        }

        @objc private func handleTextDidBeginEditing(_ note: Notification) {
            if let responder = note.object as? UIResponder {
                activeTextInput = responder
            }
        }

        @objc private func handleTextDidEndEditing(_ note: Notification) {
            if let responder = note.object as? UIResponder, activeTextInput === responder {
                activeTextInput = nil
            }
        }

        private var hasLiveActiveTextInput: Bool {
            guard let responder = activeTextInput else { return false }
            if !responder.isFirstResponder {
                activeTextInput = nil
                return false
            }
            if let view = responder as? UIView, view.window == nil {
                activeTextInput = nil
                return false
            }
            return true
        }

        @objc private func handleWindowTap() {
            observedWindow?.endEditing(true)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = observedWindow else { return false }
            let editingActive = isKeyboardVisible || hasLiveActiveTextInput
            guard editingActive else { return false }

            var insideTextInput = false
            var insideWebView = false
            var cursor = touch.view
            while let current = cursor {
                if current is UITextInput || current is UITextField || current is UITextView || current is UISearchBar {
                    insideTextInput = true
                    break
                }
                if KeyboardDismissPolicy.isWebKitClassName(NSStringFromClass(type(of: current))) {
                    insideWebView = true
                    break
                }
                cursor = current.superview
            }

            let insideKeepOpen = (!insideTextInput && !insideWebView)
                && ReChordKeyboardKeepOpenRegistry.shared.contains(touch: touch, in: window)

            return KeyboardDismissPolicy.shouldDismiss(
                isEditingSessionActive: editingActive,
                isTouchInsideTextInput: insideTextInput,
                isTouchInsideWebView: insideWebView,
                isTouchInsideKeepOpenRegion: insideKeepOpen
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
#endif
