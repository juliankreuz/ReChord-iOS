// ReChordUI — Native iOS WKWebView Spotify sign-in sheet (Android SpotifyLoginScreen.kt parity).
// Clears only Spotify cookies/WebStorage before login & on disconnect, restricts navigation to
// trusted HTTPS Spotify/OAuth hosts, captures the `sp_dc` cookie automatically on open.spotify.com,
// and provides a manual `sp_dc` token fallback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

/// Clears ONLY legacy Spotify cookies and WebStorage from `WKWebsiteDataStore.default()` on disconnect
/// so disconnecting Spotify never disturbs YouTube Music, Qobuz, or Discord WebView sessions.
/// (`SpotifyWebView` itself runs inside `.nonPersistent()` so fresh sign-ins never persist cookies to disk.)
public enum SpotifyWebSessionCleaner {
    @MainActor
    public static func clear() async {
        #if canImport(WebKit)
        await clear(dataStore: .default())
        #endif
    }

    #if canImport(WebKit)
    @MainActor
    internal static func clear(dataStore: WKWebsiteDataStore) async {
        let cookieStore = dataStore.httpCookieStore
        let cookies = await cookieStore.allCookies()
        for cookie in cookies where SpotifyWebAuthPolicy.isSpotifySessionDomain(cookie.domain) {
            await cookieStore.deleteCookie(cookie)
        }
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: dataTypes)
        let spotifyRecords = records.filter { SpotifyWebAuthPolicy.isSpotifySessionDomain($0.displayName) }
        if !spotifyRecords.isEmpty {
            await dataStore.removeData(ofTypes: dataTypes, for: spotifyRecords)
        }
    }
    #endif
}

public struct SpotifySignInSheet: View {
    public var onConnected: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isSaving = false
    @State private var loadErrorMessage: String?
    @State private var reloadToken = UUID()
    @State private var showManualTokenSheet = false
    @State private var manualTokenInput = ""
    @State private var manualTokenError: String?
    @State private var pendingManualToken: String?

    public init(onConnected: (() -> Void)? = nil) {
        self.onConnected = onConnected
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: isSaving ? "checkmark.shield" : "lock.shield")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSaving ? colors.onBackground : colors.onSurfaceVariant)
                    Text(
                        loadErrorMessage
                            ?? ReChordL10n.string(
                                "spotify_connect_subtitle",
                                fallback: "Sign in to load your playlists. Playback uses YouTube Music."
                            )
                    )
                    .font(.caption)
                    .foregroundStyle(loadErrorMessage != nil ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                    .lineLimit(2)
                    Spacer()
                    if loadErrorMessage != nil {
                        Button(ReChordL10n.string("retry", fallback: "Retry")) {
                            loadErrorMessage = nil
                            reloadToken = UUID()
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(colors.surfaceVariant)

                Divider()
                    .overlay(colors.outline)

                #if os(iOS)
                ZStack {
                    SpotifyWebView(
                        reloadToken: reloadToken,
                        onTokenCaptured: { token in
                            completeSignIn(with: token)
                        },
                        onLoadError: { message in
                            loadErrorMessage = message
                        },
                        onNavigationCommitted: {
                            loadErrorMessage = nil
                        }
                    )

                    if isSaving {
                        ZStack {
                            colors.background.opacity(0.85)
                            ProgressView()
                                .tint(colors.primary)
                        }
                        .ignoresSafeArea()
                    }
                }
                #else
                ContentUnavailableView(
                    ReChordL10n.string("spotify_sign_in", fallback: "Sign in with Spotify"),
                    systemImage: "music.note.list",
                    description: Text("Spotify WebView sign-in runs natively on iPhone and iPad.")
                )
                #endif
            }
            .navigationTitle(ReChordL10n.string("spotify_sign_in", fallback: "Sign in with Spotify"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(ReChordL10n.string("spotify_use_spdc_token", fallback: "Use sp_dc token")) {
                        manualTokenError = nil
                        showManualTokenSheet = true
                    }
                }
            }
            .sheet(isPresented: $showManualTokenSheet, onDismiss: {
                if let token = pendingManualToken {
                    pendingManualToken = nil
                    completeSignIn(with: token)
                }
            }) {
                manualTokenFallbackSheet
            }
        }
        .tint(colors.primary)
    }

    private func completeSignIn(with token: String) {
        guard !isSaving else { return }
        isSaving = true
        Task {
            await SpotifyAccountStore.shared.setCookie(token)
            onConnected?()
            dismiss()
        }
    }

    private var manualTokenFallbackSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(
                    ReChordL10n.string(
                        "spotify_canvas_setup_steps",
                        fallback: "1. Sign in at open.spotify.com in a browser.\n2. Open Developer Tools, then Application and Cookies.\n3. Copy the value of the sp_dc cookie.\n4. Paste it below."
                    )
                )
                .font(.system(size: 14))
                .foregroundStyle(colors.onSurfaceVariant)

                SecureField(
                    ReChordL10n.string("spdc_token", fallback: "sp_dc token"),
                    text: $manualTokenInput
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .font(.system(size: 14, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colors.surfaceVariant)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                )

                if let manualTokenError {
                    Text(manualTokenError)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                }

                Spacer()
            }
            .padding(16)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("spotify_use_spdc_token", fallback: "Use sp_dc token"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        showManualTokenSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("save", fallback: "Save")) {
                        guard let normalized = SpotifyWebAuthPolicy.normalizeManualSpDcInput(manualTokenInput) else {
                            manualTokenError = "Enter a valid sp_dc cookie value."
                            return
                        }
                        pendingManualToken = normalized
                        showManualTokenSheet = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
    }
}

#if os(iOS)
private struct SpotifyWebView: UIViewRepresentable {
    let reloadToken: UUID
    let onTokenCaptured: (String) -> Void
    let onLoadError: (String) -> Void
    let onNavigationCommitted: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTokenCaptured: onTokenCaptured,
            onLoadError: onLoadError,
            onNavigationCommitted: onNavigationCommitted
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Use an ephemeral in-memory store so Spotify `sp_dc` and Google/Apple/Facebook OAuth
        // cookies never persist outside Keychain or leak across YouTube Music / Qobuz sessions.
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = InnerTubeClient.mobileSafariUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )

        context.coordinator.lastReloadToken = reloadToken
        context.coordinator.startFreshLogin(in: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onTokenCaptured = onTokenCaptured
        context.coordinator.onLoadError = onLoadError
        context.coordinator.onNavigationCommitted = onNavigationCommitted
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.startFreshLogin(in: uiView)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelBackgroundWork()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var onTokenCaptured: (String) -> Void
        var onLoadError: (String) -> Void
        var onNavigationCommitted: () -> Void
        var lastReloadToken: UUID?

        private var hasCapturedToken = false
        private nonisolated(unsafe) var loginStartTask: Task<Void, Never>?
        private nonisolated(unsafe) var cookiePollTask: Task<Void, Never>?

        init(
            onTokenCaptured: @escaping (String) -> Void,
            onLoadError: @escaping (String) -> Void,
            onNavigationCommitted: @escaping () -> Void
        ) {
            self.onTokenCaptured = onTokenCaptured
            self.onLoadError = onLoadError
            self.onNavigationCommitted = onNavigationCommitted
        }

        deinit {
            loginStartTask?.cancel()
            cookiePollTask?.cancel()
        }

        func cancelBackgroundWork() {
            loginStartTask?.cancel()
            loginStartTask = nil
            cookiePollTask?.cancel()
            cookiePollTask = nil
        }

        func startFreshLogin(in webView: WKWebView) {
            cancelBackgroundWork()
            hasCapturedToken = false
            loginStartTask = Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, !Task.isCancelled else { return }
                await SpotifyWebSessionCleaner.clear(dataStore: webView.configuration.websiteDataStore)
                guard !Task.isCancelled, !self.hasCapturedToken else { return }
                webView.load(URLRequest(url: SpotifyWebAuthPolicy.loginURL))
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               let url = navigationAction.request.url,
               SpotifyWebAuthPolicy.isAllowedLoginURL(url) {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            // Only restrict top-level frame navigations so embedded OAuth/captcha subframes can load.
            if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
                let rawLower = url.absoluteString.lowercased()
                if rawLower == "about:blank" || rawLower == "about:srcdoc" || url.scheme?.lowercased() == "https" {
                    decisionHandler(.allow)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            if SpotifyWebAuthPolicy.isAllowedLoginURL(url) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            inspectCookiesIfLanded(in: webView)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            onNavigationCommitted()
            inspectCookiesIfLanded(in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inspectCookiesIfLanded(in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportLoadErrorIfRelevant(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportLoadErrorIfRelevant(error)
        }

        private func reportLoadErrorIfRelevant(_ error: Error) {
            let nsError = error as NSError
            // Ignore benign cancellations from redirects, policy denials, or dismissal.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            guard !hasCapturedToken else { return }
            onLoadError(error.localizedDescription)
        }

        private func inspectCookiesIfLanded(in webView: WKWebView) {
            guard !hasCapturedToken,
                  let url = webView.url,
                  SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(url) else {
                return
            }
            cookiePollTask?.cancel()
            cookiePollTask = Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                // Check immediately, then poll briefly in case Spotify's SPA writes sp_dc asynchronously.
                for attempt in 0..<15 {
                    guard !Task.isCancelled, !self.hasCapturedToken else { return }
                    let rawCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                    let tuples = rawCookies.map {
                        (name: $0.name, value: $0.value, domain: $0.domain, expiresDate: $0.expiresDate)
                    }
                    if let token = SpotifyWebAuthPolicy.extractSpDcToken(from: tuples) {
                        self.hasCapturedToken = true
                        self.cancelBackgroundWork()
                        webView.stopLoading()
                        self.onTokenCaptured(token)
                        return
                    }
                    if attempt < 14 {
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                }
            }
        }
    }
}
#endif
