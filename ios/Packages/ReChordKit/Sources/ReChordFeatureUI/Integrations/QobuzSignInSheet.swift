// ReChordUI — Qobuz Account, Auth Token & WKWebView Sign-In sheet (Android QobuzAccountDialog + QobuzLoginScreen parity).
// Uses an isolated non-persistent WKWebsiteDataStore so Qobuz login never touches YouTube Music, Spotify,
// or Discord cookies, hooks fetch/XHR headers to capture X-User-Auth-Token + X-App-Id, and stores all
// credentials strictly inside KeychainStore via QobuzStore.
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

public struct QobuzSignInSheet: View {
    public let store: QobuzStore
    public let onConnected: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var showWebLogin = false
    @State private var authToken = ""
    @State private var showAdvanced = false
    @State private var customAppId = ""
    @State private var customAppSecret = ""
    @State private var showAppSecret = false
    @State private var localError: String?

    public init(store: QobuzStore = .shared, onConnected: (() -> Void)? = nil) {
        self.store = store
        self.onConnected = onConnected
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var activeError: String? {
        localError ?? store.errorMessage
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.isSignedIn {
                        signedInSection
                    } else {
                        signedOutSection
                    }

                    if let error = activeError, !error.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ReChordPalette.accentRed)
                            Text(error)
                                .font(.system(size: 13))
                                .foregroundStyle(ReChordPalette.accentRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ReChordPalette.accentRed.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("qobuz_account_title", fallback: "Qobuz"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("close", fallback: "Close")) {
                        dismiss()
                    }
                    .disabled(store.isVerifying)
                }
            }
            .onAppear {
                customAppId = store.savedCustomAppId
                customAppSecret = store.savedCustomAppSecret
                localError = nil
            }
            #if os(iOS)
            .sheet(isPresented: $showWebLogin) {
                QobuzWebLoginSheet { token, capturedAppId in
                    showWebLogin = false
                    Task {
                        let manualId = customAppId.trimmingCharacters(in: .whitespacesAndNewlines)
                        let manualSecret = customAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                        let result = await store.signIn(
                            userAuthToken: token,
                            customAppId: manualId.isEmpty ? nil : manualId,
                            customAppSecret: manualSecret.isEmpty ? nil : manualSecret,
                            hintAppId: capturedAppId
                        )
                        if case .success = result {
                            localError = nil
                            onConnected?()
                        }
                    }
                }
                .environment(\.rechordThemePreference, themePreference)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            #endif
            .rechordInteractiveBackNavigation()
        }
        .interactiveDismissDisabled(store.isVerifying)
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
    }

    // MARK: - Signed-In Account Management

    private var signedInSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "hifispeaker.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 40, height: 40)
                        .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.displayName.isEmpty ? "Qobuz" : store.displayName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        if let sub = store.subscriptionLabel, !sub.isEmpty {
                            Text(sub)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                }

                if !store.canStream {
                    Text(ReChordL10n.string(
                        "qobuz_no_subscription_warning",
                        fallback: "This Qobuz account does not have an active streaming subscription, so only 30-second previews would play. ReChord will fall back to other sources."
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(ReChordPalette.accentRed)
                    .padding(.top, 4)
                }

                Text(ReChordL10n.string(
                    "qobuz_priority_note",
                    fallback: "Qobuz is tried first before add-ons and YouTube Music when Direct Source Stream is enabled."
                ))
                .font(.system(size: 13))
                .foregroundStyle(colors.onSurfaceVariant)
                .padding(.top, 2)
            }
            .padding(14)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Preferred Qobuz audio quality tier
            VStack(alignment: .leading, spacing: 8) {
                Text(ReChordL10n.string("audio_quality", fallback: "Audio Quality"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(Array(QobuzQualityTier.allCases.enumerated()), id: \.element.id) { index, tier in
                        if index > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            store.preferredQuality = tier
                        } label: {
                            HStack(spacing: 12) {
                                Text(tier.label)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if store.preferredQuality == tier {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(colors.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            HStack(spacing: 10) {
                Button {
                    Task { await store.refreshSession() }
                } label: {
                    HStack(spacing: 6) {
                        if store.isVerifying {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(ReChordL10n.string("refresh", fallback: "Refresh"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(colors.onBackground)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(colors.outline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(store.isVerifying)

                Button {
                    store.signOut()
                    localError = nil
                } label: {
                    Text(ReChordL10n.string("sign_out", fallback: "Sign out"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(ReChordPalette.accentRed.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(store.isVerifying)
            }
        }
    }

    // MARK: - Signed-Out Sign-In Options

    private var signedOutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ReChordL10n.string(
                "qobuz_vpn_regional_note",
                fallback: "Qobuz is only available in supported countries. If Qobuz blocks sign-in in your region, connect a VPN to a supported country once to sign in."
            ))
            .font(.system(size: 13))
            .foregroundStyle(colors.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)

            #if os(iOS)
            Button {
                localError = nil
                showWebLogin = true
            } label: {
                HStack(spacing: 8) {
                    if store.isVerifying {
                        ProgressView()
                            .tint(colors.onPrimary)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "safari")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    Text(ReChordL10n.string("qobuz_sign_in_web", fallback: "Sign in with Qobuz"))
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(colors.onPrimary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(colors.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.isVerifying)
            #endif

            Divider().overlay(colors.outline)

            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("qobuz_method_token", fallback: "Or sign in with Auth Token"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)

                TextField(
                    ReChordL10n.string("qobuz_token_label", fallback: "User Auth Token"),
                    text: $authToken
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .font(.system(size: 15, design: .monospaced))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(colors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(colors.outline, lineWidth: 1)
                )
                .onChange(of: authToken) { _, _ in localError = nil }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showAdvanced.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAdvanced
                            ? ReChordL10n.string("qobuz_hide_advanced", fallback: "Hide advanced")
                            : ReChordL10n.string("qobuz_show_advanced", fallback: "Advanced (App ID & Secret)"))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)

                if showAdvanced {
                    Text(ReChordL10n.string(
                        "qobuz_advanced_hint",
                        fallback: "Optional: override auto-detected Qobuz Web Player credentials."
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)

                    TextField(
                        ReChordL10n.string("qobuz_app_id_label", fallback: "App ID"),
                        text: $customAppId
                    )
                    #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                    .autocorrectionDisabled()
                    .font(.system(size: 15, design: .monospaced))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(colors.outline, lineWidth: 1)
                    )

                    HStack(spacing: 8) {
                        Group {
                            if showAppSecret {
                                TextField(
                                    ReChordL10n.string("qobuz_app_secret_label", fallback: "App Secret"),
                                    text: $customAppSecret
                                )
                            } else {
                                SecureField(
                                    ReChordL10n.string("qobuz_app_secret_label", fallback: "App Secret"),
                                    text: $customAppSecret
                                )
                            }
                        }
                        #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .monospaced))

                        Button {
                            showAppSecret.toggle()
                        } label: {
                            Image(systemName: showAppSecret ? "eye.slash" : "eye")
                                .font(.system(size: 15))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showAppSecret ? "Hide App Secret" : "Show App Secret")
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(minHeight: 44)
                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(colors.outline, lineWidth: 1)
                    )
                    .rechordKeepKeyboardOnTap()
                }

                Button {
                    submitManualToken()
                } label: {
                    HStack(spacing: 8) {
                        if store.isVerifying {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(ReChordL10n.string("sign_in", fallback: "Sign in"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(colors.onBackground)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(colors.outline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(store.isVerifying || authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
            }
        }
    }

    private func submitManualToken() {
        localError = nil
        let token = authToken
        let appId = customAppId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = customAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let result = await store.signIn(
                userAuthToken: token,
                customAppId: appId.isEmpty ? nil : appId,
                customAppSecret: secret.isEmpty ? nil : secret
            )
            if case .success = result {
                authToken = ""
                onConnected?()
            }
        }
    }
}

// MARK: - Isolated Qobuz WKWebView Login Sheet (iOS)

#if os(iOS) && canImport(WebKit)
private struct QobuzWebLoginSheet: View {
    let onTokenCaptured: (_ token: String, _ appId: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isLoading = true
    @State private var pageReady = false
    @State private var slowLoadHint = false
    @State private var geoBlocked = false
    @State private var loadErrorMessage: String?
    @State private var reloadNonce = 0

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                QobuzLoginWebView(
                    reloadNonce: reloadNonce,
                    onLoadingChanged: { loading in
                        isLoading = loading
                    },
                    onNavigationCommitted: {
                        loadErrorMessage = nil
                    },
                    onPageReady: {
                        pageReady = true
                        slowLoadHint = false
                    },
                    onGeoBlocked: {
                        geoBlocked = true
                        loadErrorMessage = nil
                        isLoading = false
                    },
                    onLoadFailed: { message in
                        loadErrorMessage = message
                        isLoading = false
                    },
                    onTokenCaptured: onTokenCaptured
                )
                .ignoresSafeArea(edges: .bottom)

                if geoBlocked {
                    VStack(spacing: 14) {
                        Image(systemName: "globe.badge.chevron.backward")
                            .font(.system(size: 32))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string(
                            "qobuz_geo_blocked_error",
                            fallback: "Qobuz is not available in this region. Connect a VPN to a Qobuz-supported country to sign in."
                        ))
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        Button {
                            geoBlocked = false
                            loadErrorMessage = nil
                            pageReady = false
                            slowLoadHint = false
                            reloadNonce &+= 1
                        } label: {
                            Text(ReChordL10n.string("retry", fallback: "Retry"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .padding(.horizontal, 22)
                                .frame(minHeight: 44)
                                .background(colors.primary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colors.background)
                } else if let loadErrorMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 32))
                            .foregroundStyle(colors.onBackground)
                        Text(loadErrorMessage)
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .multilineTextAlignment(.center)
                        Button {
                            self.loadErrorMessage = nil
                            pageReady = false
                            slowLoadHint = false
                            reloadNonce &+= 1
                        } label: {
                            Text(ReChordL10n.string("retry", fallback: "Retry"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .padding(.horizontal, 22)
                                .frame(minHeight: 44)
                                .background(colors.primary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colors.background)
                } else if !pageReady {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text(ReChordL10n.string("qobuz_web_loading", fallback: "Loading Qobuz sign-in…"))
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                        if slowLoadHint {
                            Text(ReChordL10n.string(
                                "qobuz_web_slow_hint",
                                fallback: "Taking longer than expected. If Qobuz is unavailable in your country, try connecting a VPN or use Auth Token sign-in."
                            ))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colors.background.opacity(0.92))
                }
            }
            .navigationTitle(ReChordL10n.string("qobuz_account_title", fallback: "Qobuz"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        geoBlocked = false
                        loadErrorMessage = nil
                        pageReady = false
                        slowLoadHint = false
                        reloadNonce &+= 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Reload")
                }
            }
            .task(id: reloadNonce) {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled && !pageReady && !geoBlocked && loadErrorMessage == nil {
                    slowLoadHint = true
                }
            }
        }
    }
}

private struct QobuzLoginWebView: UIViewRepresentable {
    let reloadNonce: Int
    let onLoadingChanged: (Bool) -> Void
    let onNavigationCommitted: () -> Void
    let onPageReady: () -> Void
    let onGeoBlocked: () -> Void
    let onLoadFailed: (String) -> Void
    let onTokenCaptured: (_ token: String, _ appId: String?) -> Void

    private static let loginURL = URL(string: "https://play.qobuz.com/login")!
    private static let allowedHostSuffixes = [
        "qobuz.com",
        "google.com",
        "gstatic.com",
        "googleapis.com",
        "apple.com",
        "facebook.com",
        "fbcdn.net",
        "recaptcha.net",
        "cloudflare.com",
        "hcaptcha.com",
    ]

    private static let hookScriptSource = """
    (function(){
      try {
        if (!window.__rechordQobuzHooked) {
          window.__rechordQobuzHooked = true;
          var notify = function() {
            try {
              if (window.__rechordQobuzToken && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.rechordQobuz) {
                window.webkit.messageHandlers.rechordQobuz.postMessage({
                  token: String(window.__rechordQobuzToken || ''),
                  appId: String(window.__rechordQobuzAppId || '')
                });
              }
            } catch (e) {}
          };
          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input, init) {
              try {
                var h = init && init.headers;
                if (h) {
                  var tok = h['X-User-Auth-Token'] || h['x-user-auth-token'] || (h.get && h.get('X-User-Auth-Token'));
                  var aid = h['X-App-Id'] || h['x-app-id'] || (h.get && h.get('X-App-Id'));
                  if (tok) { window.__rechordQobuzToken = tok; }
                  if (aid) { window.__rechordQobuzAppId = aid; }
                  if (tok) notify();
                }
              } catch (e) {}
              return origFetch.apply(this, arguments);
            };
          }
          var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
          XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            try {
              var k = String(name || '').toLowerCase();
              if (k === 'x-user-auth-token' && value) { window.__rechordQobuzToken = value; notify(); }
              if (k === 'x-app-id' && value) { window.__rechordQobuzAppId = value; }
            } catch (e) {}
            return origSetHeader.apply(this, arguments);
          };
        }
      } catch (e) {}
    })();
    """

    private static let inspectDomScript = """
    (function(){
      try {
        var txt = (document.body && document.body.innerText || '').trim();
        var lower = txt.toLowerCase();
        if (lower.indexOf('not available in your country') !== -1 ||
            lower.indexOf('unavailable in your country') !== -1 ||
            lower.indexOf('not yet available in your country') !== -1) {
          return 'geo_blocked';
        }
        var token = window.__rechordQobuzToken || (window.localStorage && (
          localStorage.getItem('user_auth_token') ||
          localStorage.getItem('qobuz_token')
        ));
        var appId = window.__rechordQobuzAppId || '';
        if (token) return 'token:' + appId + '|' + token;
        var hasUi = !!(document.querySelector && document.querySelector('input, form, button'));
        if (hasUi || txt.length > 20) return 'ready';
      } catch (e) {}
      return 'empty';
    })()
    """

    /// Qobuz's web player renders a full-screen `.mobileOverlay` ("needs a screen size
    /// at least 1024 pixels wide") on top of its mobile-friendly login form at phone widths.
    /// Hide only that blocker while keeping native `.mobile` scale and responsive form inputs.
    private static let mobileOverlayBypassScript = """
    (function(){
      try {
        var id = '__rechord_qobuz_mobile_css';
        if (document.getElementById(id)) return;
        var style = document.createElement('style');
        style.id = id;
        style.textContent = '.mobileOverlay, [class*="mobileOverlay"] { display: none !important; visibility: hidden !important; pointer-events: none !important; }';
        (document.head || document.documentElement).appendChild(style);
      } catch (e) {}
    })();
    """

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        let userContent = WKUserContentController()
        userContent.addUserScript(WKUserScript(
            source: Self.hookScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        userContent.addUserScript(WKUserScript(
            source: Self.mobileOverlayBypassScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        userContent.add(context.coordinator, name: "rechordQobuz")
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.attach(webView)
        webView.load(URLRequest(url: Self.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReloadNonce != reloadNonce {
            context.coordinator.lastReloadNonce = reloadNonce
            context.coordinator.resetCapture()
            uiView.load(URLRequest(url: Self.loginURL))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "rechordQobuz")
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: QobuzLoginWebView
        var lastReloadNonce: Int = 0
        private weak var webView: WKWebView?
        private var pollTask: Task<Void, Never>?
        private var didCaptureToken = false
        private var hasReportedReady = false

        init(parent: QobuzLoginWebView) {
            self.parent = parent
            self.lastReloadNonce = parent.reloadNonce
        }

        func attach(_ webView: WKWebView) {
            self.webView = webView
            startPolling()
        }

        func resetCapture() {
            didCaptureToken = false
            hasReportedReady = false
            startPolling()
        }

        func stopPolling() {
            pollTask?.cancel()
            pollTask = nil
        }

        private func startPolling() {
            pollTask?.cancel()
            pollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled, !self.didCaptureToken, let webView = self.webView else {
                        break
                    }
                    let result = try? await webView.evaluateJavaScript(QobuzLoginWebView.inspectDomScript)
                    guard !Task.isCancelled, !self.didCaptureToken, let str = result as? String else { continue }
                    if str == "geo_blocked" {
                        self.stopPolling()
                        self.parent.onGeoBlocked()
                    } else if str == "ready" {
                        if !self.hasReportedReady {
                            self.hasReportedReady = true
                            self.parent.onPageReady()
                        }
                    } else if str.hasPrefix("token:") {
                        guard let host = webView.url?.host?.lowercased(),
                              host == "qobuz.com" || host.hasSuffix(".qobuz.com") else {
                            continue
                        }
                        let payload = String(str.dropFirst("token:".count))
                        let parts = payload.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                        let appId = parts.count == 2 ? String(parts[0]) : nil
                        let token = parts.count == 2 ? String(parts[1]) : payload
                        self.handleCaptured(token: token, appId: appId)
                    }
                }
            }
        }

        private func handleCaptured(token: String, appId: String?) {
            guard !didCaptureToken, let clean = QobuzClient.normalizeAuthToken(token) else { return }
            didCaptureToken = true
            stopPolling()
            let cleanAppId = appId?.trimmingCharacters(in: .whitespacesAndNewlines)
            parent.onTokenCaptured(clean, (cleanAppId?.isEmpty == false) ? cleanAppId : nil)
        }

        private static func isAllowedHost(_ host: String) -> Bool {
            let lower = host.lowercased()
            return QobuzLoginWebView.allowedHostSuffixes.contains {
                lower == $0 || lower.hasSuffix(".\($0)")
            }
        }

        private static func shouldIgnoreNavigationError(_ error: Error) -> Bool {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return true
            }
            // WebKit reports WebKitErrorDomain code 102 ("Frame load interrupted") when decidePolicyFor cancels a load.
            if nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102 {
                return true
            }
            return false
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "rechordQobuz" else { return }
            let originHost = message.frameInfo.securityOrigin.host.lowercased()
            guard originHost == "qobuz.com" || originHost.hasSuffix(".qobuz.com") else { return }
            guard let body = message.body as? [String: Any],
                  let token = body["token"] as? String else { return }
            let appId = body["appId"] as? String
            handleCaptured(token: token, appId: appId)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            hasReportedReady = false
            parent.onLoadingChanged(true)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            parent.onNavigationCommitted()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoadingChanged(false)
            if let urlStr = webView.url?.absoluteString, QobuzBundleExtractor.isGeoBlockedURL(urlStr) {
                parent.onGeoBlocked()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if Self.shouldIgnoreNavigationError(error) { return }
            parent.onLoadFailed(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if Self.shouldIgnoreNavigationError(error) { return }
            parent.onLoadFailed(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               url.scheme?.lowercased() == "https",
               let host = url.host,
               Self.isAllowedHost(host) {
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
            let isMainFrame = navigationAction.targetFrame?.isMainFrame != false
            if isMainFrame && QobuzBundleExtractor.isGeoBlockedURL(url.absoluteString) {
                parent.onGeoBlocked()
                decisionHandler(.cancel)
                return
            }
            let rawLower = url.absoluteString.lowercased()
            if !isMainFrame && (rawLower == "about:blank" || rawLower == "about:srcdoc") {
                decisionHandler(.allow)
                return
            }
            guard url.scheme?.lowercased() == "https",
                  let host = url.host else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(Self.isAllowedHost(host) ? .allow : .cancel)
        }
    }
}
#endif
