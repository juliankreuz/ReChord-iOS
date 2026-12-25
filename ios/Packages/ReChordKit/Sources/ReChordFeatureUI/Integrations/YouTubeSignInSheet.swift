// ReChordUI — Native iOS WKWebView YouTube Music sign-in sheet (Android YtMusicLoginScreen.kt parity).
// Uses authentic iOS/iPadOS Mobile Safari User-Agent, clears stale cookies, probes verified LOGGED_IN ytcfg metadata,
// filters cookies strictly to music.youtube.com, normalizes DATASYNC_ID, and includes a manual cookie fallback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

public struct YouTubeSignInSheet: View {
    public let online: OnlineMusicStore
    public let mode: YouTubeSignInMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var statusMessage = "Sign in to YouTube Music, then confirm once your account loads."
    @State private var detectedSession: YouTubeSessionCredentials?
    @State private var isSaving = false
    @State private var showManualCookieSheet = false
    @State private var manualCookieInput = ""
    @State private var manualCookieError: String?

    public init(online: OnlineMusicStore, mode: YouTubeSignInMode = .replaceActive) {
        self.online = online
        self.mode = mode
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: detectedSession != nil ? "checkmark.shield" : "lock.shield")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(detectedSession != nil ? colors.onBackground : colors.onSurfaceVariant)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(colors.surfaceVariant)

                Divider()
                    .overlay(colors.outline)

                #if os(iOS)
                YouTubeWebView { credentials in
                    detectedSession = credentials
                    statusMessage = "Account ready. Switch channel if needed, then tap Use This Account."
                }
                #else
                ContentUnavailableView(
                    "iOS Sign-In Sheet",
                    systemImage: "person.crop.circle.badge.checkmark",
                    description: Text("YouTube Music WebView sign-in runs natively on iPhone and iPad.")
                )
                #endif

                if let credentials = detectedSession {
                    VStack(spacing: 0) {
                        Divider()
                            .overlay(colors.outline)
                        Button {
                            guard !isSaving else { return }
                            isSaving = true
                            statusMessage = "Saving session securely in iOS Keychain..."
                            Task {
                                await online.applyYouTubeSession(credentials, mode: mode)
                                dismiss()
                                Task { await online.refreshAllFeedsAfterAuthChange() }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isSaving {
                                    ProgressView()
                                        .tint(colors.onPrimary)
                                } else {
                                    Image(systemName: "checkmark.circle.fill")
                                }
                                Text(isSaving ? "Saving…" : "Use This Account")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(colors.primary)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(colors.background)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: detectedSession != nil)
            .navigationTitle(mode == .addAccount ? "Add Account" : "YouTube Music")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Paste Cookie") {
                        manualCookieError = nil
                        showManualCookieSheet = true
                    }
                }
            }
            .sheet(isPresented: $showManualCookieSheet) {
                manualCookieFallbackSheet
            }
        }
        .tint(colors.primary)
    }

    private var manualCookieFallbackSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("If Google blocks embedded sign-in on your network or account, sign in on music.youtube.com in Safari and paste the Cookie header below.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)

                TextEditor(text: $manualCookieInput)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(minHeight: 150)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    )
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                if let manualCookieError {
                    Text(manualCookieError)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                }

                Spacer()
            }
            .padding(16)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Paste Cookie")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showManualCookieSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = manualCookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard InnerTubeClient.extractSAPISID(fromCookie: trimmed) != nil else {
                            manualCookieError = "Cookie must contain a valid SAPISID or __Secure-3PAPISID token."
                            return
                        }
                        showManualCookieSheet = false
                        isSaving = true
                        Task {
                            await online.applyYouTubeSession(YouTubeSessionCredentials(cookie: trimmed), mode: mode)
                            dismiss()
                            Task { await online.refreshAllFeedsAfterAuthChange() }
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
    }
}

#if os(iOS)
private struct YouTubeWebView: UIViewRepresentable {
    private static let loginURLString =
        "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&prompt=select_account&continue=https%3A%2F%2Fmusic.youtube.com%2F"

    private static let ytcfgProbeScript = """
    (function() {
        try {
            var cfg = window.ytcfg;
            if (!cfg || typeof cfg.get !== 'function') return null;
            var get = function(key) {
                var value = cfg.get(key);
                return (value === undefined || value === null || value === '') ? null : String(value);
            };
            return JSON.stringify({
                loggedIn: !!cfg.get('LOGGED_IN'),
                pageId: get('DELEGATED_SESSION_ID'),
                dataSyncId: get('DATASYNC_ID'),
                authUser: get('SESSION_INDEX') || '0',
                visitorData: get('VISITOR_DATA'),
                clientVersion: get('INNERTUBE_CLIENT_VERSION')
            });
        } catch (e) {
            return null;
        }
    })();
    """

    let onSessionDetected: (YouTubeSessionCredentials) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSessionDetected: onSessionDetected)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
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

        // Clear stale Google / YouTube cookies before fresh sign-in (matching Android YtMusicLoginScreen.kt)
        Task { @MainActor [weak webView] in
            guard let webView else { return }
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
            let cookies = await cookieStore.allCookies()
            for cookie in cookies {
                let domain = cookie.domain.lowercased()
                if domain.contains("google.com") || domain.contains("youtube.com") {
                    await cookieStore.deleteCookie(cookie)
                }
            }
            if let url = URL(string: Self.loginURLString) {
                webView.load(URLRequest(url: url))
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    private struct YtCfgPayload: Decodable {
        let loggedIn: Bool
        let pageId: String?
        let dataSyncId: String?
        let authUser: String?
        let visitorData: String?
        let clientVersion: String?
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onSessionDetected: (YouTubeSessionCredentials) -> Void
        private var lastReportedKey: String?

        init(onSessionDetected: @escaping (YouTubeSessionCredentials) -> Void) {
            self.onSessionDetected = onSessionDetected
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let host = webView.url?.host?.lowercased(),
                  host.contains("music.youtube.com") else {
                return
            }
            probeSignedInSession(in: webView)
        }

        private func probeSignedInSession(in webView: WKWebView) {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                // Scope strictly to music.youtube.com / .youtube.com cookies (prevents .google.com SAPISID collisions).
                let header = InnerTubeClient.filterYouTubeMusicCookies(cookies)
                guard InnerTubeClient.extractSAPISID(fromCookie: header) != nil else {
                    return
                }

                var meta: YtCfgPayload?
                if let raw = try? await webView.evaluateJavaScript(YouTubeWebView.ytcfgProbeScript) as? String,
                   let data = raw.data(using: .utf8) {
                    meta = try? JSONDecoder().decode(YtCfgPayload.self, from: data)
                }
                // Match Android YtMusicLoginScreen.kt: require LOGGED_IN == true so anonymous DATASYNC_ID is never adopted.
                guard let meta, meta.loggedIn else {
                    return
                }

                let normalizedPageId = meta.pageId?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPageId = (normalizedPageId?.isEmpty == false) ? normalizedPageId : nil
                let normalizedSyncId = cleanPageId ?? InnerTubeClient.normalizeDataSyncId(meta.dataSyncId)

                let credentials = YouTubeSessionCredentials(
                    cookie: header,
                    dataSyncId: normalizedSyncId,
                    pageId: cleanPageId,
                    authUser: meta.authUser ?? "0",
                    visitorData: meta.visitorData,
                    clientVersion: meta.clientVersion,
                    loggedIn: true
                )
                let fingerprint = "\(credentials.cookie)|\(credentials.pageId ?? "")|\(credentials.dataSyncId ?? "")|\(credentials.authUser)"
                guard fingerprint != self.lastReportedKey else { return }
                self.lastReportedKey = fingerprint
                self.onSessionDetected(credentials)
            }
        }
    }
}
#endif
