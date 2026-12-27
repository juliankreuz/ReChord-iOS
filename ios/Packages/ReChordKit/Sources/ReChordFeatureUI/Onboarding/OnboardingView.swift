// ReChordFeatureUI — Fresh-install 2-step HIG onboarding flow (Android OnboardingScreen.kt parity).
// Step 1: Collects listener display name (synced with Listen Together nickname).
// Step 2: Optional YouTube Music sign-in or skip, auto-advancing when already signed in.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import ReChordNetwork
import SwiftUI

public struct OnboardingView: View {
    public let settings: AppSettings
    public let online: OnlineMusicStore
    public let listenTogether: ListenTogetherStore
    public let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur

    private enum Step: Int {
        case name = 0
        case connect = 1
    }

    @State private var step: Step = .name
    @State private var nameInput: String
    @State private var paletteIndex: Int = 0
    @State private var showYouTubeSignIn = false
    @FocusState private var isNameFieldFocused: Bool

    private static let maxNameLength = 40

    private static let welcomePalettes: [ArtworkTintSample] = [
        // Studio graphite & monochrome silver glow
        ArtworkTintSample(
            primaryRed: 0.34, primaryGreen: 0.36, primaryBlue: 0.40,
            secondaryRed: 0.16, secondaryGreen: 0.17, secondaryBlue: 0.20,
            blob1Red: 0.42, blob1Green: 0.44, blob1Blue: 0.48,
            blob2Red: 0.26, blob2Green: 0.28, blob2Blue: 0.32,
            blob3Red: 0.36, blob3Green: 0.34, blob3Blue: 0.32,
            blob4Red: 0.20, blob4Green: 0.22, blob4Blue: 0.25,
            meshBaseRed: 0.05, meshBaseGreen: 0.05, meshBaseBlue: 0.06
        ),
        // Deep ocean slate & cool studio teal
        ArtworkTintSample(
            primaryRed: 0.14, primaryGreen: 0.42, primaryBlue: 0.46,
            secondaryRed: 0.08, secondaryGreen: 0.20, secondaryBlue: 0.24,
            blob1Red: 0.16, blob1Green: 0.48, blob1Blue: 0.52,
            blob2Red: 0.20, blob2Green: 0.34, blob2Blue: 0.42,
            blob3Red: 0.14, blob3Green: 0.38, blob3Blue: 0.36,
            blob4Red: 0.14, blob4Green: 0.24, blob4Blue: 0.28,
            meshBaseRed: 0.04, meshBaseGreen: 0.06, meshBaseBlue: 0.07
        ),
        // Warm studio amber & bronze
        ArtworkTintSample(
            primaryRed: 0.58, primaryGreen: 0.32, primaryBlue: 0.20,
            secondaryRed: 0.26, secondaryGreen: 0.14, secondaryBlue: 0.10,
            blob1Red: 0.64, blob1Green: 0.36, blob1Blue: 0.20,
            blob2Red: 0.48, blob2Green: 0.24, blob2Blue: 0.18,
            blob3Red: 0.40, blob3Green: 0.26, blob3Blue: 0.20,
            blob4Red: 0.46, blob4Green: 0.26, blob4Blue: 0.16,
            meshBaseRed: 0.07, meshBaseGreen: 0.05, meshBaseBlue: 0.04
        ),
    ]

    private static let connectPalette = ArtworkTintSample(
        primaryRed: 0.72, primaryGreen: 0.14, primaryBlue: 0.18,
        secondaryRed: 0.32, secondaryGreen: 0.08, secondaryBlue: 0.14,
        blob1Red: 0.80, blob1Green: 0.14, blob1Blue: 0.18,
        blob2Red: 0.52, blob2Green: 0.12, blob2Blue: 0.26,
        blob3Red: 0.64, blob3Green: 0.18, blob3Blue: 0.14,
        blob4Red: 0.36, blob4Green: 0.10, blob4Blue: 0.22,
        meshBaseRed: 0.08, meshBaseGreen: 0.04, meshBaseBlue: 0.05
    )

    public init(
        settings: AppSettings,
        online: OnlineMusicStore,
        listenTogether: ListenTogetherStore,
        onComplete: @escaping () -> Void
    ) {
        self.settings = settings
        self.online = online
        self.listenTogether = listenTogether
        self.onComplete = onComplete
        let seed = settings.userDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = listenTogether.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        self._nameInput = State(initialValue: seed.isEmpty ? fallback : seed)
    }

    private var reduceMotion: Bool {
        systemReduceMotion || settings.reduceAnimation || settings.highPerformanceMode
    }

    private var trimmedName: String {
        nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activePalette: ArtworkTintSample {
        switch step {
        case .name:
            return Self.welcomePalettes[paletteIndex % Self.welcomePalettes.count]
        case .connect:
            return Self.connectPalette
        }
    }

    public var body: some View {
        ZStack {
            // Animated full-screen ambient mesh backdrop with legibility scrim
            DynamicMeshBackdropView(tint: activePalette, reduceBlur: reduceDynamicBlur)
                .ignoresSafeArea()
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.4), value: paletteIndex)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: step)

            LinearGradient(
                colors: [
                    Color.black.opacity(0.18),
                    Color.black.opacity(0.32),
                    Color.black.opacity(0.62),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                isNameFieldFocused = false
            }

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                Group {
                    switch step {
                    case .name:
                        nameStepContent
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .move(edge: .leading).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)
                                    )
                            )
                    case .connect:
                        connectStepContent
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .trailing).combined(with: .opacity)
                                    )
                            )
                    }
                }
                .frame(maxWidth: 460, maxHeight: .infinity)
                .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .task(id: step) {
            guard step == .name, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5.5))
                guard !Task.isCancelled else { break }
                paletteIndex = (paletteIndex + 1) % Self.welcomePalettes.count
            }
        }
        .sheet(isPresented: $showYouTubeSignIn) {
            YouTubeSignInSheet(online: online, mode: .replaceActive)
                .preferredColorScheme(.dark)
        }
        .onChange(of: online.isSignedInToYouTube) { _, signedIn in
            if signedIn && step == .connect {
                showYouTubeSignIn = false
                finishOnboarding()
            }
        }
    }

    // MARK: - Top Navigation & Step Indicator

    private var topBar: some View {
        ZStack {
            HStack {
                if step == .connect {
                    Button {
                        ReChordHaptics.tap(enabled: settings.hapticFeedback)
                        if reduceMotion {
                            step = .name
                        } else {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                                step = .name
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.14), in: Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("onboarding_back", fallback: "Back"))
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }

            // Two-step progress pills
            HStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { index in
                    let active = step.rawValue == index
                    Capsule(style: .continuous)
                        .fill(active ? Color.white : Color.white.opacity(0.28))
                        .frame(width: active ? 22 : 7, height: 5)
                        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: step)
                }
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: - Step 1: Welcome & Name

    private var nameStepContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)

            VStack(spacing: isNameFieldFocused ? 14 : 20) {
                ReChordLogoMark(color: .white, size: isNameFieldFocused ? 48 : 72)
                    .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: isNameFieldFocused)

                Text(ReChordL10n.string("onboarding_title", fallback: "Millions of songs, stream on ReChord"))
                    .font(.system(size: isNameFieldFocused ? 24 : 30, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isNameFieldFocused)
            }

            Spacer(minLength: 20)

            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("onboarding_name_prompt", fallback: "What should we call you?"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .padding(.leading, 4)

                HStack(spacing: 10) {
                    TextField(
                        "",
                        text: $nameInput,
                        prompt: Text(ReChordL10n.string("onboarding_name_hint", fallback: "Your name"))
                            .foregroundStyle(.white.opacity(0.45))
                    )
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .tint(.white)
                    .focused($isNameFieldFocused)
                    .submitLabel(.next)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    .textContentType(.name)
                    #endif
                    .onChange(of: nameInput) { _, newValue in
                        if newValue.count > Self.maxNameLength {
                            nameInput = String(newValue.prefix(Self.maxNameLength))
                        }
                    }
                    .onSubmit {
                        if !trimmedName.isEmpty {
                            advanceFromNameStep()
                        }
                    }

                    if !nameInput.isEmpty {
                        Button {
                            nameInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(.white.opacity(0.48))
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ReChordL10n.string("clear", fallback: "Clear"))
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 54)
                .background(.white.opacity(0.12), in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            .white.opacity(isNameFieldFocused ? 0.56 : 0.22),
                            lineWidth: isNameFieldFocused ? 1.25 : 0.85
                        )
                )
                .rechordKeepKeyboardOnTap()

                Text(
                    ReChordL10n.string(
                        "onboarding_name_footer",
                        fallback: "Friends see this when you Listen Together. You can change it later in Settings."
                    )
                )
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.64))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
                .padding(.top, 2)
            }

            Spacer(minLength: 24)

            Button {
                advanceFromNameStep()
            } label: {
                Text(ReChordL10n.string("onboarding_next", fallback: "Next"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(trimmedName.isEmpty ? Color.white.opacity(0.52) : Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(
                        trimmedName.isEmpty ? Color.white.opacity(0.16) : Color.white,
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(.white.opacity(trimmedName.isEmpty ? 0.14 : 0), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .disabled(trimmedName.isEmpty)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Step 2: Connect YouTube Account

    private var connectStepContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.14))
                        .frame(width: 80, height: 80)
                        .overlay(
                            Circle()
                                .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                        )
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text(ReChordL10n.string("onboarding_connect_title", fallback: "Connect your YouTube account"))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(
                    ReChordL10n.string(
                        "onboarding_connect_body",
                        fallback: "Bring your library, playlists and mixes with you, and start a Listen Together party with friends."
                    )
                )
                .font(.body)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 32)

            VStack(spacing: 12) {
                Button {
                    ReChordHaptics.medium(enabled: settings.hapticFeedback)
                    showYouTubeSignIn = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 18, weight: .semibold))
                        Text(ReChordL10n.string("onboarding_sign_in_google", fallback: "Sign in with Google"))
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(Color.white, in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    ReChordHaptics.tap(enabled: settings.hapticFeedback)
                    finishOnboarding()
                } label: {
                    Text(ReChordL10n.string("onboarding_skip_sign_in", fallback: "Skip sign in"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(.white.opacity(0.14), in: Capsule(style: .continuous))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(.white.opacity(0.24), lineWidth: 0.85)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 20)
        }
    }

    // MARK: - Actions

    private func advanceFromNameStep() {
        let name = trimmedName
        guard !name.isEmpty else { return }
        ReChordHaptics.medium(enabled: settings.hapticFeedback)
        isNameFieldFocused = false
        settings.userDisplayName = name
        if listenTogether.nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            listenTogether.nickname = name
        }
        if online.isSignedInToYouTube || settings.appMode == .localOnly {
            finishOnboarding()
        } else if reduceMotion {
            step = .connect
        } else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                step = .connect
            }
        }
    }

    private func finishOnboarding() {
        settings.hasCompletedOnboarding = true
        onComplete()
    }
}
