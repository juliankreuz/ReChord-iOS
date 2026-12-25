// ReChordUI — Frosted Switch Account & Brand Channel overlay (Android AccountProfileSelector.kt parity).
// Groups all saved Google accounts and their Personal/Brand YouTube profiles, plus Add account,
// Manage accounts (sign out individual accounts), and Settings actions.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import ReChordNetwork
import SwiftUI

/// Frosted overlay shown when tapping the top-right user profile avatar while signed in.
public struct AccountProfileSelectorView: View {
    public let online: OnlineMusicStore
    public let onDismiss: () -> Void
    public let onAddAccount: () -> Void
    public let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var isManaging: Bool = false
    @State private var pendingSignOutAccount: GoogleAccountSession?
    @State private var isDismissing: Bool = false
    @GestureState private var isCardDragAlive: Bool = false
    @State private var cardDragAxis: FloatingCardDismissAxis = .undecided
    @State private var cardDragOffset: CGSize = .zero

    public init(
        online: OnlineMusicStore,
        onDismiss: @escaping () -> Void,
        onAddAccount: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.online = online
        self.onDismiss = onDismiss
        self.onAddAccount = onAddAccount
        self.onOpenSettings = onOpenSettings
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var totalProfileRowCount: Int {
        max(1, online.googleAccounts.reduce(0) { $0 + max(1, $1.profiles.count) })
    }

    private func resetCardDragOffset() {
        guard cardDragOffset != .zero else { return }
        if systemReduceMotion {
            cardDragOffset = .zero
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                cardDragOffset = .zero
            }
        }
    }

    public var body: some View {
        let isRTL = layoutDirection == .rightToLeft
        let dragDistance = max(abs(Double(cardDragOffset.width)), abs(Double(cardDragOffset.height)))
        let dismissProgress = GestureNavigationMath.dismissProgress(offset: dragDistance, travel: 150.0)
        let swiftUIOffset = CGSize(
            width: CGFloat(GestureNavigationMath.swiftUIOffsetX(physicalX: Double(cardDragOffset.width), isRTL: isRTL)),
            height: cardDragOffset.height
        )

        ZStack(alignment: .topTrailing) {
            Color.black.opacity(max(0, 0.45 * (1.0 - dismissProgress)))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isDismissing else { return }
                    isDismissing = true
                    onDismiss()
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Dismiss Switch Account")

            selectorCard
                .padding(.top, 56)
                .padding(.horizontal, 16)
                .offset(systemReduceMotion ? .zero : swiftUIOffset)
                .opacity(max(0.35, 1.0 - dismissProgress * 0.65))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .updating($isCardDragAlive) { _, alive, _ in
                            alive = true
                        }
                        .onChanged { value in
                            guard !isDismissing else { return }
                            if cardDragAxis == .undecided {
                                let resolved = GestureNavigationMath.resolveFloatingCardDismissAxis(
                                    dx: Double(value.translation.width),
                                    dy: Double(value.translation.height),
                                    isRTL: isRTL,
                                    allowUpward: totalProfileRowCount <= 4
                                )
                                guard resolved != .undecided else { return }
                                cardDragAxis = resolved
                            }
                            switch cardDragAxis {
                            case .dismissTrailing:
                                let dx = isRTL ? min(0, value.translation.width) : max(0, value.translation.width)
                                cardDragOffset = CGSize(width: dx * 0.72, height: 0)
                            case .dismissUp:
                                cardDragOffset = CGSize(width: 0, height: min(0, value.translation.height) * 0.72)
                            case .undecided, .rejected:
                                break
                            }
                        }
                        .onEnded { value in
                            let latched = cardDragAxis
                            cardDragAxis = .undecided
                            guard !isDismissing else { return }
                            guard latched == .dismissTrailing || latched == .dismissUp else {
                                resetCardDragOffset()
                                return
                            }
                            if GestureNavigationMath.shouldCommitFloatingCardDismiss(
                                axis: latched,
                                dx: Double(value.translation.width),
                                dy: Double(value.translation.height),
                                velocityX: Double(value.velocity.width),
                                velocityY: Double(value.velocity.height),
                                isRTL: isRTL
                            ) {
                                isDismissing = true
                                onDismiss()
                            } else {
                                resetCardDragOffset()
                            }
                        }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topTrailing)))
        }
        .onChange(of: isCardDragAlive) { _, alive in
            if !alive && !isDismissing && (cardDragAxis != .undecided || cardDragOffset != .zero) {
                cardDragAxis = .undecided
                resetCardDragOffset()
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            onDismiss()
        }
        .confirmationDialog(
            ReChordL10n.string("sign_out", fallback: "Sign out"),
            isPresented: Binding(
                get: { pendingSignOutAccount != nil },
                set: { if !$0 { pendingSignOutAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let account = pendingSignOutAccount {
                Button(ReChordL10n.string("sign_out", fallback: "Sign out"), role: .destructive) {
                    let id = account.accountId
                    pendingSignOutAccount = nil
                    Task {
                        await online.removeAccount(accountId: id)
                        if online.googleAccounts.isEmpty {
                            onDismiss()
                        }
                    }
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                pendingSignOutAccount = nil
            }
        } message: {
            if let account = pendingSignOutAccount {
                let label = !account.email.isEmpty ? account.email : (account.name.isEmpty ? "YouTube Music" : account.name)
                Text("Sign out of \(label)?")
            }
        }
        .task {
            await online.loadChannels()
        }
    }

    private var profilesListContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if online.googleAccounts.isEmpty {
                fallbackSingleAccountRow
            } else {
                ForEach(Array(online.googleAccounts.enumerated()), id: \.element.accountId) { index, account in
                    if index > 0 {
                        Divider()
                            .overlay(colors.outline.opacity(0.65))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                    }
                    accountSection(account)
                }
            }
        }
    }

    private var selectorCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Switch Account")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(colors.onBackground)

                Spacer()

                if online.isLoadingChannels {
                    ProgressView()
                        .controlSize(.small)
                        .tint(colors.primary)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(colors.surfaceVariant.opacity(0.85)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReChordL10n.string("close", fallback: "Close"))
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if totalProfileRowCount > 4 {
                ScrollView {
                    profilesListContent
                }
                .frame(height: 270)
            } else {
                profilesListContent
            }

            Divider()
                .overlay(colors.outline.opacity(0.8))
                .padding(.top, 8)

            VStack(spacing: 0) {
                actionRow(icon: "plus", title: "Add account") {
                    onDismiss()
                    onAddAccount()
                }

                Divider()
                    .overlay(colors.outline.opacity(0.45))
                    .padding(.leading, 50)

                actionRow(
                    icon: isManaging ? "checkmark" : "xmark.circle",
                    title: isManaging ? ReChordL10n.string("done", fallback: "Done") : "Manage accounts"
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        isManaging.toggle()
                    }
                }

                Divider()
                    .overlay(colors.outline.opacity(0.45))
                    .padding(.leading, 50)

                actionRow(icon: "gearshape", title: ReChordL10n.string("settings", fallback: "Settings")) {
                    onDismiss()
                    onOpenSettings()
                }
            }
            .padding(.bottom, 6)
        }
        .frame(maxWidth: 340)
        .background(
            cardShape.fill(colors.surface.opacity(colors.isDark ? 0.74 : 0.84))
        )
        .rechordGlassSurface(in: cardShape)
        .shadow(color: .black.opacity(0.32), radius: 24, y: 12)
    }

    @ViewBuilder
    private func accountSection(_ account: GoogleAccountSession) -> some View {
        let sectionHeader = !account.email.isEmpty ? account.email : account.name
        if !sectionHeader.isEmpty || isManaging {
            HStack {
                Text(sectionHeader.isEmpty ? "YouTube Music" : sectionHeader)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
                Spacer()
                if isManaging {
                    Button {
                        pendingSignOutAccount = account
                    } label: {
                        Text(ReChordL10n.string("sign_out", fallback: "Sign out"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(ReChordPalette.accentRed.opacity(0.14))
                            )
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }

        let profiles = account.profiles.isEmpty
            ? [YouTubeProfile(
                profileId: account.activeProfileId ?? account.accountId,
                name: account.name.isEmpty ? "YouTube Music" : account.name,
                handle: account.email,
                avatarURL: online.activeAccountId == account.accountId ? online.currentAccount?.avatarURL : nil
            )]
            : account.profiles

        ForEach(profiles) { profile in
            let isSelected = (account.accountId == online.activeAccountId)
                && (profile.profileId == (online.activeProfileId ?? account.resolvedActiveProfile?.profileId))
            let subtitle: String = {
                if !profile.handle.isEmpty {
                    return profile.handle
                }
                return profile.isBrandAccount ? "Brand account" : "Personal"
            }()

            Button {
                guard !isManaging else { return }
                onDismiss()
                Task {
                    await online.selectProfile(accountId: account.accountId, profileId: profile.profileId)
                }
            } label: {
                HStack(spacing: 12) {
                    SongArtworkView(
                        remoteURL: profile.avatarURL ?? (isSelected ? online.activeAvatarURL : nil),
                        size: 38,
                        cornerRadius: 19,
                        placeholderSymbol: "person.fill"
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name.isEmpty ? "YouTube Music" : profile.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(colors.primary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var fallbackSingleAccountRow: some View {
        HStack(spacing: 12) {
            SongArtworkView(
                remoteURL: online.activeAvatarURL,
                size: 38,
                cornerRadius: 19,
                placeholderSymbol: "person.fill"
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(online.activeAccountDisplayName ?? "YouTube Music")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                if let email = online.currentAccount?.email, !email.isEmpty {
                    Text(email)
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(colors.primary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .frame(width: 22, alignment: .center)

                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onBackground)

                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
