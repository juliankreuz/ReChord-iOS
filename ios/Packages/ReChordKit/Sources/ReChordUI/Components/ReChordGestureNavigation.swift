// ReChordUI — App-wide Apple HIG gesture navigation helpers.
// 1. `ReChordInteractivePopEnabler`: keeps UIKit's `interactivePopGestureRecognizer` (and iOS 26
//    `interactiveContentPopGestureRecognizer`) active across all `NavigationStack` screens,
//    guards against root-stack freezes, yields leading-edge horizontal `UIScrollView`s so
//    carousels/shelves never swallow edge swipe-back, and handles Apple HIG tab re-tap
//    pop-to-root (with `onAlreadyAtRoot` callback for scroll-to-top).
// 2. `rechordLeadingEdgeBackSwipe`: RTL-aware leading-edge horizontal back gesture for inline
//    sub-panes (Now Playing Lyrics/Queue, Context Menu Sleep Timer sub-panel) with 1:1 preview
//    offset and `@GestureState` cancellation safety.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - NavigationStack Interactive Pop Enabler (iOS 18 & iOS 26)

#if os(iOS)
private struct ReChordInteractivePopEnabler: UIViewControllerRepresentable {
    let popToRootToken: Int
    let enablesTabReselectPop: Bool
    let onAlreadyAtRoot: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(initialPopToken: popToRootToken)
    }

    func makeUIViewController(context: Context) -> BridgeViewController {
        let controller = BridgeViewController()
        controller.onAttachedToHierarchy = { [weak coordinator = context.coordinator] bridge in
            coordinator?.attach(from: bridge, enablesTabReselectPop: enablesTabReselectPop)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: BridgeViewController, context: Context) {
        context.coordinator.onAlreadyAtRoot = onAlreadyAtRoot
        context.coordinator.attach(from: uiViewController, enablesTabReselectPop: enablesTabReselectPop)
        context.coordinator.handlePopToRootIfNeeded(token: popToRootToken)
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class BridgeViewController: UIViewController {
        var onAttachedToHierarchy: ((BridgeViewController) -> Void)?

        var resolvedNavigationController: UINavigationController? {
            if let direct = navigationController {
                return direct
            }
            var cursor = parent
            while let current = cursor {
                if let nav = current as? UINavigationController {
                    return nav
                }
                if let nav = current.navigationController {
                    return nav
                }
                cursor = current.parent
            }
            return nil
        }

        var resolvedTabBarController: UITabBarController? {
            if let direct = tabBarController {
                return direct
            }
            var cursor = parent
            while let current = cursor {
                if let tab = current as? UITabBarController {
                    return tab
                }
                if let tab = current.tabBarController {
                    return tab
                }
                cursor = current.parent
            }
            return nil
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            onAttachedToHierarchy?(self)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onAttachedToHierarchy?(self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAttachedToHierarchy?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var navigationController: UINavigationController?
        private weak var tabBarController: UITabBarController?
        private weak var observedTabBar: UITabBar?
        private var tabBarTapRecognizer: UITapGestureRecognizer?
        private var preTapSelectedIndex: Int = NSNotFound
        private var preTapSelectedTabID: String?
        private var preTapWasActiveTab = false
        private var lastHandledPopToken: Int
        private var lastPopActionTimestamp: Double?
        var onAlreadyAtRoot: (() -> Void)?

        init(initialPopToken: Int) {
            self.lastHandledPopToken = initialPopToken
        }

        private var isNavigationStackVisible: Bool {
            guard let nav = navigationController else { return false }
            return nav.isViewLoaded && nav.view.window != nil && !nav.view.isHidden
        }

        func attach(from bridge: BridgeViewController, enablesTabReselectPop: Bool) {
            if let nav = bridge.resolvedNavigationController {
                navigationController = nav
                // Preserve UIKit's native interactive pop delegate (_UINavigationInteractiveTransition)
                // so both screen-edge pop (iOS 18+) and full-screen content pop (iOS 26+) work natively.
                nav.interactivePopGestureRecognizer?.isEnabled = true
                if #available(iOS 26.0, *) {
                    nav.interactiveContentPopGestureRecognizer?.isEnabled = true
                }
            }

            guard enablesTabReselectPop, let tabBarController = bridge.resolvedTabBarController else {
                return
            }
            self.tabBarController = tabBarController

            let tabBar = tabBarController.tabBar
            if observedTabBar !== tabBar {
                detachTabBarTap()
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleTabBarTap(_:)))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                tabBar.addGestureRecognizer(tap)
                observedTabBar = tabBar
                tabBarTapRecognizer = tap
            }
        }

        func detach() {
            detachTabBarTap()
            navigationController = nil
            tabBarController = nil
        }

        private func detachTabBarTap() {
            if let tap = tabBarTapRecognizer, let bar = observedTabBar {
                bar.removeGestureRecognizer(tap)
            }
            tabBarTapRecognizer = nil
            observedTabBar = nil
        }

        func handlePopToRootIfNeeded(token: Int) {
            guard token != lastHandledPopToken else { return }
            lastHandledPopToken = token
            DispatchQueue.main.async { [weak self] in
                self?.performPopToRootOrScrollTop()
            }
        }

        private func performPopToRootOrScrollTop() {
            if let nav = navigationController, nav.transitionCoordinator != nil {
                return
            }
            let now = CACurrentMediaTime()
            guard GestureNavigationMath.shouldAcceptTabReselect(
                now: now,
                lastHandledAt: lastPopActionTimestamp
            ) else {
                return
            }
            lastPopActionTimestamp = now

            if let nav = navigationController, nav.viewControllers.count > 1 {
                nav.popToRootViewController(animated: true)
            } else {
                onAlreadyAtRoot?()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === tabBarTapRecognizer,
                  let tabBarController,
                  let tabBar = observedTabBar,
                  isNavigationStackVisible else {
                preTapWasActiveTab = false
                return false
            }
            let location = touch.location(in: tabBar)
            guard location.x >= 12,
                  location.x <= tabBar.bounds.width - 12,
                  location.y >= 0,
                  location.y <= tabBar.bounds.height else {
                preTapWasActiveTab = false
                return false
            }
            preTapSelectedIndex = tabBarController.selectedIndex
            preTapSelectedTabID = tabBarController.selectedTab?.identifier
            preTapWasActiveTab = true
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === tabBarTapRecognizer
        }

        @objc private func handleTabBarTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  preTapWasActiveTab,
                  let tabBarController else {
                preTapWasActiveTab = false
                preTapSelectedIndex = NSNotFound
                preTapSelectedTabID = nil
                return
            }
            let capturedIndex = preTapSelectedIndex
            let capturedTabID = preTapSelectedTabID
            preTapWasActiveTab = false
            preTapSelectedIndex = NSNotFound
            preTapSelectedTabID = nil
            // Defer one main runloop turn so UITabBarController finishes switching tabs first.
            DispatchQueue.main.async { [weak self, weak tabBarController] in
                guard let self, let tabBarController else { return }
                guard self.isNavigationStackVisible else { return }
                guard tabBarController.selectedIndex == capturedIndex,
                      tabBarController.selectedTab?.identifier == capturedTabID else {
                    return
                }
                guard tabBarController.presentedViewController == nil else { return }
                self.performPopToRootOrScrollTop()
            }
        }
    }
}
#endif

// MARK: - Leading-Edge Back Swipe Modifier (Inline Sub-Panes & Sub-Panels)

private struct ReChordLeadingEdgeBackSwipeModifier: ViewModifier {
    let isEnabled: Bool
    let reduceMotion: Bool
    let hapticEnabled: Bool
    let edgeWidth: Double
    let applyVisualOffset: Bool
    let onBack: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @GestureState private var isGestureAlive = false
    @State private var containerFrame: CGRect = .zero
    @State private var axis: EdgeBackSwipeAxis = .undecided
    @State private var visualOffsetX: CGFloat = 0

    private var isRTL: Bool {
        layoutDirection == .rightToLeft
    }

    private var effectiveReduceMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .offset(x: applyVisualOffset ? visualOffsetX : 0)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                if abs(newFrame.minX - containerFrame.minX) > 1
                    || abs(newFrame.width - containerFrame.width) > 1 {
                    containerFrame = newFrame
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: CGFloat(GestureNavigationMath.edgeBackTouchSlop), coordinateSpace: .global)
                    .updating($isGestureAlive) { _, alive, _ in
                        alive = true
                    }
                    .onChanged { value in
                        guard isEnabled else {
                            resetDrag(animated: false)
                            return
                        }
                        if axis == .undecided {
                            let localStartX = Double(value.startLocation.x - containerFrame.minX)
                            guard GestureNavigationMath.isWithinLeadingEdge(
                                startX: localStartX,
                                containerWidth: Double(containerFrame.width),
                                isRTL: isRTL,
                                edgeWidth: edgeWidth
                            ) else {
                                axis = .rejected
                                return
                            }
                            let resolved = GestureNavigationMath.resolveEdgeBackAxis(
                                dx: Double(value.translation.width),
                                dy: Double(value.translation.height),
                                isRTL: isRTL
                            )
                            guard resolved != .undecided else { return }
                            axis = resolved
                        }

                        guard axis == .back else { return }
                        if applyVisualOffset && !effectiveReduceMotion {
                            visualOffsetX = CGFloat(
                                GestureNavigationMath.edgeBackVisualOffset(
                                    dx: Double(value.translation.width),
                                    isRTL: isRTL
                                )
                            )
                        }
                    }
                    .onEnded { value in
                        let latched = axis
                        axis = .undecided
                        guard isEnabled, latched == .back else {
                            resetDrag(animated: true)
                            return
                        }
                        let shouldCommit = GestureNavigationMath.shouldCommitEdgeBack(
                            dx: Double(value.translation.width),
                            velocityX: Double(value.velocity.width),
                            isRTL: isRTL
                        )
                        if shouldCommit {
                            visualOffsetX = 0
                            ReChordHaptics.tick(enabled: hapticEnabled)
                            onBack()
                        } else {
                            resetDrag(animated: true)
                        }
                    },
                isEnabled: isEnabled
            )
            .onChange(of: isGestureAlive) { _, alive in
                if !alive && (axis != .undecided || visualOffsetX != 0) {
                    axis = .undecided
                    resetDrag(animated: true)
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled {
                    axis = .undecided
                    resetDrag(animated: false)
                }
            }
    }

    private func resetDrag(animated: Bool) {
        if !animated || effectiveReduceMotion {
            visualOffsetX = 0
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                visualOffsetX = 0
            }
        }
    }
}

public extension View {
    /// Ensures native iOS interactive swipe-back (`interactivePopGestureRecognizer` on iOS 18+
    /// and `interactiveContentPopGestureRecognizer` on iOS 26+) works smoothly across pushed
    /// screens inside a `NavigationStack`, including alongside horizontal shelves/carousels.
    /// When `popToRootToken` increments, pops the enclosing `NavigationStack` back to root
    /// or invokes `onAlreadyAtRoot` when already at root (for scroll-to-top).
    @ViewBuilder
    func rechordInteractiveBackNavigation(
        popToRootToken: Int = 0,
        enablesTabReselectPop: Bool = true,
        onAlreadyAtRoot: (() -> Void)? = nil
    ) -> some View {
        #if os(iOS)
        self.background(
            ReChordInteractivePopEnabler(
                popToRootToken: popToRootToken,
                enablesTabReselectPop: enablesTabReselectPop,
                onAlreadyAtRoot: onAlreadyAtRoot
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
        #else
        self.onChange(of: popToRootToken) { _, _ in
            onAlreadyAtRoot?()
        }
        #endif
    }

    /// Attaches an RTL-aware leading-edge horizontal back-swipe gesture for inline sub-panes
    /// (e.g., Now Playing Lyrics / Queue panes or in-place sub-panels) without blocking vertical
    /// scrolling or trailing row swipe actions.
    func rechordLeadingEdgeBackSwipe(
        isEnabled: Bool = true,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        edgeWidth: Double = GestureNavigationMath.leadingEdgeWidth,
        applyVisualOffset: Bool = true,
        onBack: @escaping () -> Void
    ) -> some View {
        modifier(
            ReChordLeadingEdgeBackSwipeModifier(
                isEnabled: isEnabled,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticEnabled,
                edgeWidth: edgeWidth,
                applyVisualOffset: applyVisualOffset,
                onBack: onBack
            )
        )
    }
}
