// ReChordUI — Native iOS WKWebView YouTube Music sign-in sheet extracting session cookies into Keychain.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordNetwork
import SwiftUI
#if canImport(WebKit)
import WebKit
#endif

public struct YouTubeSignInSheet: View {
    public let online: OnlineMusicStore
    @Environment(\.dismiss) private var dismiss
    @State private var statusMessage = "Sign in to YouTube Music to sync your Home shelves, Library, and Likes."
    @State private var isCapturing = false

    public init(online: OnlineMusicStore) {
        self.online = online
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.secondary)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)

                #if os(iOS)
                YouTubeWebView { cookieHeader in
                    guard !isCapturing else { return }
                    isCapturing = true
                    statusMessage = "Session captured securely in iOS Keychain!"
                    Task {
                        await online.saveYouTubeCookie(cookieHeader)
                        dismiss()
                    }
                }
                #else
                ContentUnavailableView(
                    "iOS Sign-In Sheet",
                    systemImage: "person.crop.circle.badge.checkmark",
                    description: Text("YouTube Music WebView sign-in runs natively on iPhone and iPad.")
                )
                #endif
            }
            .navigationTitle("YouTube Music")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

#if os(iOS)
private struct YouTubeWebView: UIViewRepresentable {
    let onCookieCaptured: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookieCaptured: onCookieCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = PlayerClientProfile.webUserAgent
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://music.youtube.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookieCaptured: (String) -> Void
        private var captured = false

        init(onCookieCaptured: @escaping (String) -> Void) {
            self.onCookieCaptured = onCookieCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !captured,
                  let host = webView.url?.host?.lowercased(),
                  host.contains("music.youtube.com") else {
                return
            }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                let ytCookies = cookies.filter {
                    let d = $0.domain.lowercased()
                    return d.contains("youtube.com") || d.contains("google.com")
                }
                let header = ytCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                if InnerTubeClient.extractSAPISID(fromCookie: header) != nil {
                    self.captured = true
                    Task { @MainActor in
                        self.onCookieCaptured(header)
                    }
                }
            }
        }
    }
}
#endif
