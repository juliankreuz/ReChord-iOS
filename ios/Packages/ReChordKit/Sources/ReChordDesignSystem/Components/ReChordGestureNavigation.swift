// ReChordUI — App-wide Apple HIG gesture navigation helpers.
// 1. `ReChordInteractivePopEnabler`: keeps UIKit's `interactivePopGestureRecognizer` (and iOS 26
//    `interactiveContentPopGestureRecognizer`) enabled across `NavigationStack` screens while
//    preserving UIKit's native transition delegate, and handles Apple HIG tab re-tap pop-to-root
//    (with `onAlreadyAtRoot` callback for scroll-to-top) while filtering out minimized tab-bar
//    expansion taps, accessory controls, and active full-screen overlays.
// 2. `rechordLeadingEdgeBackSwipe`: RTL-aware leading-edge horizontal back gesture for inline
//    sub-panes (Now Playing Lyrics/Queue, Context Menu Sleep Timer sub-panel) with 1:1 preview
//    offset, `NowPlayingSheetGestureState` arbitration, and `@GestureState` cancellation safety.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Root Overlay Blocking Environment Key

private struct ReChordTabReselectBlockedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    /// Set `true` by `ReChordRootView` while a SwiftUI overlay (e.g. `NowPlayingSheetHost` or
    /// `AccountProfileSelectorView`) covers the tab shell so tab-bar re-tap handlers stay inert.
    var rechordTabReselectBlocked: Bool {
        get { self[ReChordTabReselectBlockedKey.self] }
        set { self[ReChordTabReselectBlockedKey.self] = newValue }
    }
}

// MARK: - NavigationStack Interactive Pop Enabler (iOS 18 & iOS 26)

#if os(iOS)
private struct ReChordInteractivePopEnabler: UIViewControllerRepresentable {
    let popToRootToken: Int
    let enablesTabReselectPop: Bool
    let isTabReselectBlocked: Bool
    let onAlreadyAtRoot: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            initialPopToken: popToRootToken,
            enablesTabReselectPop: enablesTabReselectPop,
            isTabReselectBlocked: isTabReselectBlocked
        )
    }

    func makeUIViewController(context: Context) -> BridgeViewController {
        let controller = BridgeViewController()
        controller.onAttachedToHierarchy = { [weak coordinator = context.coordinator] bridge in
            coordinator?.attach(from: bridge)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: BridgeViewController, context: Context) {
        context.coordinator.onAlreadyAtRoot = onAlreadyAtRoot
        context.coordinator.enablesTabReselectPop = enablesTabReselectPop
        context.coordinator.isTabReselectBlocked = isTabReselectBlocked
        context.coordinator.attach(from: uiViewController)
        context.coordinator.handlePopToRootIfNeeded(token: popToRootToken)
    }

    static func dismantleUIViewController(_ uiViewController: BridgeViewController, coordinator: Coordinator) {
        uiViewController.onAttachedToHierarchy = nil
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
        private var preTapTabBarWidth: CGFloat = 0
        private var preTapWasActiveTab = false
        private var lastHandledPopToken: Int
        private var lastPopActionTimestamp: Double?
        var enablesTabReselectPop: Bool
        var isTabReselectBlocked: Bool
        var onAlreadyAtRoot: (() -> Void)?

        init(initialPopToken: Int, enablesTabReselectPop: Bool, isTabReselectBlocked: Bool) {
            self.lastHandledPopToken = initialPopToken
            self.enablesTabReselectPop = enablesTabReselectPop
            self.isTabReselectBlocked = isTabReselectBlocked
        }

        private var isNavigationStackVisible: Bool {
            guard let nav = navigationController else { return false }
            return nav.isViewLoaded && nav.view.window != nil && !nav.view.isHidden
        }

        func attach(from bridge: BridgeViewController) {
            if let nav = bridge.resolvedNavigationController {
                let isNewNav = navigationController !== nav
                navigationController = nav
                // Preserve UIKit's native interactive pop delegate (_UINavigationInteractiveTransition)
                // so both screen-edge pop (iOS 18+) and full-screen content pop (iOS 26+) work natively.
                // Enable when first attaching so views that intentionally disable interactive pop later
                // are not overridden on every SwiftUI body refresh.
                if isNewNav {
                    nav.interactivePopGestureRecognizer?.isEnabled = true
                    if #available(iOS 26.0, *) {
                        nav.interactiveContentPopGestureRecognizer?.isEnabled = true
                    }
                }
            }

            guard enablesTabReselectPop, let tabBarController = bridge.resolvedTabBarController else {
                detachTabBarTap()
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
            guard !isTabReselectBlocked else { return }
            if let nav = navigationController {
                guard nav.transitionCoordinator == nil,
                      nav.presentedViewController == nil else {
                    return
                }
            }
            if let tab = tabBarController, tab.presentedViewController != nil {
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

        /// Returns `true` only when `touch` landed on an actual tab-bar item target rather than
        /// empty tab-bar chrome, a SwiftUI bottom accessory (`MiniPlayerAccessory`), a sidebar
        /// button, or a minimized iOS 26 pill awaiting expansion.
        private func isLikelyTabItemTouch(_ touch: UITouch, in tabBar: UITabBar) -> Bool {
            guard let hitView = touch.view, hitView !== tabBar else {
                return false
            }

            // Walk ancestors from hitView up to tabBar; reject SwiftUI accessory hosting views
            // and ordinary UIButtons (such as sidebar toggles or inline MiniPlayer buttons).
            var cursor: UIView? = hitView
            var foundControlOrItem = false
            while let view = cursor, view !== tabBar {
                let className = NSStringFromClass(type(of: view))
                if className.contains("HostingView") || className.contains("BottomAccessory") {
                    return false
                }
                if view is UIButton {
                    return false
                }
                if view is UIControl || className.contains("TabBarButton") || className.contains("TabBarItem") || className.contains("Platter") {
                    foundControlOrItem = true
                }
                cursor = view.superview
            }
            guard foundControlOrItem else { return false }

            // On iOS 26 `.tabBarMinimizeBehavior(.onScrollDown)`, a minimized tab bar shrinks
            // horizontally into a compact pill (much narrower than the container window). Tapping
            // it expands the bar rather than re-selecting the active tab.
            if let windowWidth = tabBar.window?.bounds.width,
               windowWidth > 0,
               (tabBar.items?.count ?? 0) >= 3,
               tabBar.bounds.width < windowWidth * 0.55 {
                return false
            }

            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === tabBarTapRecognizer,
                  enablesTabReselectPop,
                  !isTabReselectBlocked,
                  let tabBarController,
                  let tabBar = observedTabBar,
                  isNavigationStackVisible,
                  tabBarController.presentedViewController == nil,
                  navigationController?.presentedViewController == nil else {
                preTapWasActiveTab = false
                return false
            }
            let location = touch.location(in: tabBar)
            guard location.x >= 0,
                  location.x <= tabBar.bounds.width,
                  location.y >= 0,
                  location.y <= tabBar.bounds.height,
                  isLikelyTabItemTouch(touch, in: tabBar) else {
                preTapWasActiveTab = false
                return false
            }
            preTapSelectedIndex = tabBarController.selectedIndex
            preTapSelectedTabID = tabBarController.selectedTab?.identifier
            preTapTabBarWidth = tabBar.bounds.width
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
                  !isTabReselectBlocked,
                  let tabBarController else {
                preTapWasActiveTab = false
                preTapSelectedIndex = NSNotFound
                preTapSelectedTabID = nil
                preTapTabBarWidth = 0
                return
            }
            let capturedIndex = preTapSelectedIndex
            let capturedTabID = preTapSelectedTabID
            let capturedWidth = preTapTabBarWidth
            preTapWasActiveTab = false
            preTapSelectedIndex = NSNotFound
            preTapSelectedTabID = nil
            preTapTabBarWidth = 0
            // Defer one main runloop turn so UITabBarController finishes switching tabs or expanding
            // a minimized bar first.
            DispatchQueue.main.async { [weak self, weak tabBarController] in
                guard let self, let tabBarController else { return }
                guard self.enablesTabReselectPop, !self.isTabReselectBlocked else { return }
                guard self.isNavigationStackVisible else { return }
                // If tapping expanded/collapsed the tab bar (iOS 26 minimize behavior), do not pop.
                if let bar = self.observedTabBar, abs(bar.bounds.width - capturedWidth) > 2 {
                    return
                }
                guard tabBarController.selectedIndex == capturedIndex,
                      tabBarController.selectedTab?.identifier == capturedTabID else {
                    return
                }
                guard tabBarController.presentedViewController == nil,
                      self.navigationController?.presentedViewController == nil else {
                    return
                }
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
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isGestureAlive = false
    @State private var containerFrame: CGRect = .zero
    @State private var axis: EdgeBackSwipeAxis = .undecided
    @State private var visualOffsetX: CGFloat = 0
    @State private var gestureLockToken = UUID()

    private var isRTL: Bool {
        layoutDirection == .rightToLeft
    }

    private var effectiveReduceMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    private var hasConflictingSheetOrChildGesture: Bool {
        guard let state = sheetGestureState else { return false }
        if state.isSheetDragging { return true }
        let otherTokens = state.activeChildGestureTokens.subtracting([gestureLockToken])
        return !otherTokens.isEmpty
    }

    func body(content: Content) -> some View {
        let swiftUIOffsetX = CGFloat(
            GestureNavigationMath.swiftUIOffsetX(
                physicalX: Double(visualOffsetX),
                isRTL: isRTL
            )
        )

        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                if abs(newFrame.minX - containerFrame.minX) > 1
                    || abs(newFrame.width - containerFrame.width) > 1 {
                    containerFrame = newFrame
                }
            }
            .offset(x: applyVisualOffset ? swiftUIOffsetX : 0)
            .simultaneousGesture(
                DragGesture(minimumDistance: CGFloat(GestureNavigationMath.edgeBackTouchSlop), coordinateSpace: .global)
                    .updating($isGestureAlive) { _, alive, _ in
                        alive = true
                    }
                    .onChanged { value in
                        guard isEnabled else {
                            releaseGestureLock()
                            resetDrag(animated: false)
                            return
                        }
                        if hasConflictingSheetOrChildGesture {
                            if axis != .rejected {
                                axis = .rejected
                                releaseGestureLock()
                                resetDrag(animated: false)
                            }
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
                            if resolved == .back {
                                sheetGestureState?.setChildGestureActive(true, token: gestureLockToken)
                            }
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
                        releaseGestureLock()
                        guard isEnabled, latched == .back, !hasConflictingSheetOrChildGesture else {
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
                    releaseGestureLock()
                    resetDrag(animated: true)
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled {
                    axis = .undecided
                    releaseGestureLock()
                    resetDrag(animated: false)
                }
            }
            .onDisappear {
                axis = .undecided
                visualOffsetX = 0
                releaseGestureLock()
            }
    }

    private func releaseGestureLock() {
        sheetGestureState?.setChildGestureActive(false, token: gestureLockToken)
    }

    private func resetDrag(animated: Bool) {
        guard visualOffsetX != 0 else { return }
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
    /// and `interactiveContentPopGestureRecognizer` on iOS 26+) stays enabled across pushed
    /// screens inside a `NavigationStack` while preserving UIKit's native transition delegate.
    /// When `popToRootToken` increments or the active tab is re-tapped, pops the enclosing
    /// `NavigationStack` back to root or invokes `onAlreadyAtRoot` when already at root.
    @ViewBuilder
    func rechordInteractiveBackNavigation(
        popToRootToken: Int = 0,
        enablesTabReselectPop: Bool = true,
        onAlreadyAtRoot: (() -> Void)? = nil
    ) -> some View {
        #if os(iOS)
        modifier(
            ReChordInteractiveBackNavigationModifier(
                popToRootToken: popToRootToken,
                enablesTabReselectPop: enablesTabReselectPop,
                onAlreadyAtRoot: onAlreadyAtRoot
            )
        )
        #else
        self.onChange(of: popToRootToken) { _, _ in
            onAlreadyAtRoot?()
        }
        #endif
    }

    /// Attaches an RTL-aware leading-edge horizontal back-swipe gesture for inline sub-panes
    /// (e.g., Now Playing Lyrics / Queue panes or in-place sub-panels) without blocking vertical
    /// scrolling, scrubbers, or trailing row swipe actions.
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

#if os(iOS)
private struct ReChordInteractiveBackNavigationModifier: ViewModifier {
    let popToRootToken: Int
    let enablesTabReselectPop: Bool
    let onAlreadyAtRoot: (() -> Void)?

    @Environment(\.rechordTabReselectBlocked) private var isTabReselectBlocked

    func body(content: Content) -> some View {
        content.background(
            ReChordInteractivePopEnabler(
                popToRootToken: popToRootToken,
                enablesTabReselectPop: enablesTabReselectPop,
                isTabReselectBlocked: isTabReselectBlocked,
                onAlreadyAtRoot: onAlreadyAtRoot
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }
}
#endif
