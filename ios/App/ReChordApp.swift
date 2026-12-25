// ReChord for iOS — Universal iPhone & iPad App Entry Point (iOS 26+ Liquid Glass).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE in repository root).

import MetricKit
import OSLog
import ReChordNetwork
import ReChordUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Collects on-device animation hitch, hang, and crash diagnostics via Apple MetricKit (zero external tracking).
private final class ReChordMetricsSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.rechord.ios", category: "MetricKit")

    override init() {
        super.init()
        MXMetricManager.shared.add(self)
    }

    deinit {
        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            if let animation = payload.animationMetrics {
                logger.info("MetricKit scroll hitch time ratio: \(animation.scrollHitchTimeRatio.value, privacy: .public)")
            }
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let crashes = payload.crashDiagnostics, !crashes.isEmpty {
                logger.error("MetricKit received \(crashes.count, privacy: .public) crash diagnostic(s)")
            }
            if let hangs = payload.hangDiagnostics, !hangs.isEmpty {
                logger.error("MetricKit received \(hangs.count, privacy: .public) hang diagnostic(s)")
            }
        }
    }
}

#if os(iOS)
/// Lets the Now Playing "Rotate player" pill temporarily pin the screen to landscape or portrait,
/// and bridges iOS background URLSession completion events into `BackgroundDownloadSession`.
@MainActor
final class ReChordAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ReChordAppContainer.supportedInterfaceOrientations
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        final class CompletionBox: @unchecked Sendable {
            private var handler: (() -> Void)?
            init(_ handler: @escaping () -> Void) { self.handler = handler }
            @MainActor func invokeOnce() {
                handler?()
                handler = nil
            }
        }
        let box = CompletionBox(completionHandler)
        BackgroundDownloadSession.shared.handleEventsForBackgroundURLSession(
            identifier: identifier,
            completionHandler: {
                Task { @MainActor in
                    box.invokeOnce()
                }
            }
        )
    }
}
#endif

@main
struct ReChordApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ReChordAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var container: ReChordAppContainer
    private let metricsSubscriber = ReChordMetricsSubscriber()

    init() {
        _container = State(initialValue: ReChordAppContainer())
    }

    var body: some Scene {
        WindowGroup {
            ReChordRootView(
                player: container.player,
                library: container.library,
                online: container.online,
                statsStore: container.statsStore,
                remoteLibraries: container.remoteLibraries,
                jellyfin: container.jellyfinStore,
                listenTogether: container.listenTogether,
                incomingDeepLink: container.incomingDeepLink,
                onConsumeDeepLink: { container.consumeDeepLink() }
            )
                .onOpenURL { url in
                    container.handleIncomingURL(url)
                }
                .onChange(of: container.settings.qobuzEnabled) { _, enabled in
                    container.online.qobuzEnabled = enabled
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .active:
                        container.handleSceneActive(true, isInactive: false)
                    case .background:
                        container.handleSceneActive(false, isInactive: false)
                    case .inactive:
                        container.handleSceneActive(false, isInactive: true)
                    @unknown default:
                        break
                    }
                }
                .task {
                    await container.runPostLaunchBootstrapIfNeeded()
                }
                #if canImport(UIKit)
                .task {
                    let warnings = AsyncStream<Void> { continuation in
                        let token = NotificationCenter.default.addObserver(
                            forName: UIApplication.didReceiveMemoryWarningNotification,
                            object: nil,
                            queue: .main
                        ) { _ in
                            continuation.yield(())
                        }
                        let box = ObserverTokenBox(token)
                        continuation.onTermination = { _ in
                            NotificationCenter.default.removeObserver(box.token)
                        }
                    }
                    for await _ in warnings {
                        await container.handleMemoryWarning()
                    }
                }
                #endif
        }
    }
}

#if canImport(UIKit)
private final class ObserverTokenBox: @unchecked Sendable {
    let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
}
#endif
