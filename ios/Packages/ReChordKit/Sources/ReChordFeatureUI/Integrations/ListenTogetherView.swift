// Listen Together Party screen (Android ListenTogetherScreen.kt parity).
import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Listen Together Party Screen (Android ListenTogetherScreen.kt + Sheets Parity)

enum PartySheet: Identifiable {
    case create
    case joinCode
    case confirm(PartyPreview, String?)
    case invite

    var id: String {
        switch self {
        case .create: return "create"
        case .joinCode: return "joinCode"
        case .confirm(let preview, _): return "confirm-\(preview.code)"
        case .invite: return "invite"
        }
    }
}

public struct ListenTogetherView: View {
    public let store: ListenTogetherStore
    public let player: ReChordPlayerEngine
    public let avatarURL: URL?
    public let defaultDisplayName: String?
    public let initialInviteCode: String?
    public let initialInviteServerURL: String?
    public let showDoneButton: Bool
    public let isSignedIn: Bool
    public let onSignIn: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var activeSheet: PartySheet?
    @State private var showServerEditor = false
    @State private var copiedRoomCode = false
    @State private var showLeavePartyConfirm = false
    @State private var pendingShowInvite = false
    @State private var copyCodeResetTask: Task<Void, Never>?
    @State private var didHandleInitialInvite = false
    @State private var inviteLookupError: String?

    public init(
        store: ListenTogetherStore,
        player: ReChordPlayerEngine,
        avatarURL: URL? = nil,
        defaultDisplayName: String? = nil,
        initialInviteCode: String? = nil,
        initialInviteServerURL: String? = nil,
        showDoneButton: Bool = false,
        isSignedIn: Bool = true,
        onSignIn: (() -> Void)? = nil
    ) {
        self.store = store
        self.player = player
        self.avatarURL = avatarURL
        self.defaultDisplayName = defaultDisplayName
        self.initialInviteCode = initialInviteCode
        self.initialInviteServerURL = initialInviteServerURL
        self.showDoneButton = showDoneButton
        self.isSignedIn = isSignedIn
        self.onSignIn = onSignIn
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var reduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation
    }

    private var preferredNickname: String {
        let saved = store.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !saved.isEmpty { return saved }
        return defaultDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if !isSignedIn && !store.inParty {
                    signInGateSection
                }

                serverHealthSection

                if store.inParty {
                    inPartySections
                } else {
                    landingSection
                }

                customServerSection
            }
            .padding(.bottom, 36)
        }
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("Listen Together")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if showDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        dismiss()
                    }
                }
            }
        }
        .task {
            await store.refreshServerStatus()
        }
        .task(id: "\(initialInviteCode ?? "")-\(isSignedIn)") {
            guard isSignedIn,
                  !didHandleInitialInvite,
                  let code = initialInviteCode,
                  !code.isEmpty else {
                return
            }
            didHandleInitialInvite = true
            if store.inParty {
                if store.party.roomCode.uppercased() != code.uppercased() {
                    inviteLookupError = "Leave your current Listen Together party before joining \(code.uppercased())."
                }
                return
            }
            let result = await store.previewParty(code: code, serverURL: initialInviteServerURL)
            guard !Task.isCancelled,
                  !store.inParty,
                  activeSheet == nil,
                  !showServerEditor else {
                return
            }
            switch result {
            case .success(let preview):
                activeSheet = .confirm(preview, initialInviteServerURL)
            case .failure(let error):
                inviteLookupError = error.localizedDescription
            }
        }
        .alert(
            ReChordL10n.string("listen_together", fallback: "Listen Together"),
            isPresented: Binding(
                get: { inviteLookupError != nil },
                set: { if !$0 { inviteLookupError = nil } }
            )
        ) {
            Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {
                inviteLookupError = nil
            }
        } message: {
            Text(inviteLookupError ?? "")
        }
        .sheet(item: $activeSheet, onDismiss: {
            if pendingShowInvite {
                pendingShowInvite = false
                if store.inParty {
                    activeSheet = .invite
                }
            }
        }) { sheet in
            switch sheet {
            case .create:
                CreatePartySheet(
                    store: store,
                    avatarURL: avatarURL,
                    initialNickname: preferredNickname,
                    colors: colors
                ) {
                    pendingShowInvite = true
                    activeSheet = nil
                }
            case .joinCode:
                JoinPartySheet(
                    store: store,
                    colors: colors
                ) { preview, serverOverride in
                    activeSheet = .confirm(preview, serverOverride)
                }
            case .confirm(let preview, let serverOverride):
                JoinConfirmSheet(
                    store: store,
                    preview: preview,
                    serverOverride: serverOverride,
                    avatarURL: avatarURL,
                    initialNickname: preferredNickname,
                    colors: colors
                ) {
                    activeSheet = nil
                }
            case .invite:
                InviteSheet(
                    store: store,
                    colors: colors
                )
            }
        }
        .sheet(isPresented: $showServerEditor) {
            PartyServerEditorSheet(store: store, colors: colors)
        }
        .confirmationDialog(
            ReChordL10n.string("leave_party", fallback: "Leave party?"),
            isPresented: $showLeavePartyConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("leave_party", fallback: "Leave party"), role: .destructive) {
                store.leaveParty()
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(store.isHost
                ? ReChordL10n.string("leave_party_host_message", fallback: "Leaving will end or transfer the active listening session.")
                : ReChordL10n.string("leave_party_guest_message", fallback: "You will disconnect from the current Listen Together room."))
        }
        .onDisappear {
            pendingShowInvite = false
            copyCodeResetTask?.cancel()
            copyCodeResetTask = nil
        }
    }

    // MARK: - Google Account Sign-In Gate

    private var signInGateSection: some View {
        ReChordSettingsGroup(
            header: ReChordL10n.string("account_required", fallback: "Account required"),
            footer: ReChordL10n.string(
                "listen_together_sign_in_footer",
                fallback: "Listening together needs a Google account, so everyone in the party can see who else is in it."
            ),
            topSpacing: 14,
            colors: colors
        ) {
            if let onSignIn {
                Button {
                    onSignIn()
                } label: {
                    ReChordSettingsRow(
                        icon: "person.crop.circle",
                        title: ReChordL10n.string("sign_in_with_google", fallback: "Sign in with Google"),
                        subtitle: ReChordL10n.string("not_signed_in", fallback: "Not signed in"),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            } else {
                ReChordSettingsRow(
                    icon: "person.crop.circle",
                    title: ReChordL10n.string("sign_in_with_google", fallback: "Sign in with Google"),
                    subtitle: ReChordL10n.string(
                        "listen_together_sign_in_settings_hint",
                        fallback: "Sign in under Settings › Account & Integrations"
                    ),
                    colors: colors
                )
            }
        }
    }

    // MARK: - Top Server Health Row

    private var serverHealthSection: some View {
        ReChordSettingsGroup(topSpacing: (!isSignedIn && !store.inParty) ? 18 : 14, colors: colors) {
            Button {
                Task { await store.refreshServerStatus() }
            } label: {
                PartyServerHealthRow(health: store.serverHealth, colors: colors)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Not In Party: Landing View

    private var landingSection: some View {
        VStack(spacing: 20) {
            GlowingPartyAvatar(
                avatarURL: avatarURL,
                displayName: preferredNickname,
                reduceMotion: reduceMotion,
                colors: colors
            )
            .padding(.top, 28)

            VStack(spacing: 8) {
                Text("Listen together")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)

                Text("Play the same music in real time with friends.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if let err = store.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 13))
                    .foregroundStyle(ReChordPalette.accentRed)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            VStack(spacing: 10) {
                Button {
                    activeSheet = .create
                } label: {
                    Text("Create party")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            Capsule()
                                .fill(colors.primary)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isSignedIn)
                .opacity(isSignedIn ? 1.0 : 0.45)

                Button {
                    activeSheet = .joinCode
                } label: {
                    Text("Join with a code")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            Capsule()
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            Capsule()
                                .stroke(colors.outline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isSignedIn)
                .opacity(isSignedIn ? 1.0 : 0.45)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
        }
        .padding(.bottom, 12)
    }

    // MARK: - In Party View

    @ViewBuilder
    private var inPartySections: some View {
        let spacedCode = store.party.roomCode.map(String.init).joined(separator: " ")

        ReChordSettingsGroup(header: "Party room", colors: colors) {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text(store.isHost ? "You are hosting" : "Connected to party")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)

                    Text(spacedCode)
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.onBackground)
                        .tracking(2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.top, 4)

                HStack(spacing: 10) {
                    Button {
                        copyTextToPasteboard(store.party.roomCode)
                        copiedRoomCode = true
                        copyCodeResetTask?.cancel()
                        copyCodeResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.8))
                            guard !Task.isCancelled else { return }
                            copiedRoomCode = false
                        }
                    } label: {
                        Label(copiedRoomCode ? "Copied" : "Copy code", systemImage: copiedRoomCode ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                Capsule()
                                    .fill(colors.background.opacity(0.65))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(colors.outline, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        activeSheet = .invite
                    } label: {
                        Label("Invite", systemImage: "qrcode")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                Capsule()
                                    .fill(colors.primary)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }

        ReChordSettingsGroup(header: "Now playing", colors: colors) {
            let trackTitle = store.party.trackTitle ?? player.currentSong?.title ?? "Nothing playing yet"
            let trackArtist = store.party.trackArtist ?? player.currentSong?.artist ?? "Start a track to sync with the room"
            let rttText: String? = store.clock.sampleCount > 0
                ? "\(ReChordSafeMath.safeRoundedInt(store.clock.bestRttMs, min: 0, max: 99_999)) ms"
                : nil

            ReChordSettingsRow(
                icon: store.party.isPlaying ? "waveform" : "music.note",
                title: trackTitle,
                subtitle: trackArtist,
                value: rttText,
                colors: colors
            )

            ReChordRowDivider(colors: colors)

            let canControlPlayback = !store.hostOnlyControls || store.isHost
            let syncDisabled = player.currentSong == nil || !canControlPlayback
            Button {
                store.sendPlaybackCommand(
                    type: player.isPlaying ? "play" : "pause",
                    positionMs: player.clock.currentTime * 1000.0,
                    song: player.currentSong
                )
            } label: {
                ReChordSettingsRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Sync current track",
                    subtitle: !canControlPlayback
                        ? "Only the host can control playback"
                        : (player.currentSong == nil ? "Play a song first" : "Broadcast your current track and position"),
                    colors: colors
                )
            }
            .buttonStyle(.plain)
            .disabled(syncDisabled)
            .opacity(syncDisabled ? 0.5 : 1.0)
        }

        ReChordSettingsGroup(
            header: "Listeners (\(store.partyMembers.count) of \(store.maxMembers))",
            colors: colors
        ) {
            if store.isHost {
                HStack(spacing: 14) {
                    Image(systemName: "person.3")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Party size")
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Text("Up to \(store.maxMembers) listeners")
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 12) {
                        let minCap = max(2, store.partyMembers.count)
                        Button {
                            store.setCapacity(store.maxMembers - 1)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(store.maxMembers > minCap ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.maxMembers <= minCap)

                        Text("\(store.maxMembers)")
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(colors.onBackground)
                            .frame(minWidth: 22)

                        Button {
                            store.setCapacity(store.maxMembers + 1)
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(store.maxMembers < 10 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.maxMembers >= 10)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ReChordRowDivider(colors: colors)

                HStack(spacing: 14) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Host-only controls")
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Text("Only you can skip, seek, or change tracks")
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Spacer(minLength: 8)

                    Toggle("Host-only controls", isOn: Binding(
                        get: { store.hostOnlyControls },
                        set: { store.setHostOnlyControls($0) }
                    ))
                    .labelsHidden()
                    .tint(colors.isDark ? Color(white: 0.45) : .black)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ReChordRowDivider(colors: colors)

                HStack(spacing: 12) {
                    Image(systemName: "infinity")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("party_autoplay", fallback: "Party autoplay"))
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string(
                            "party_autoplay_desc",
                            fallback: "Share autoplay tracks in the party queue when your queue ends"
                        ))
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Spacer(minLength: 8)

                    Toggle(ReChordL10n.string("party_autoplay", fallback: "Party autoplay"), isOn: Binding(
                        get: { store.partyAutoplayEnabled },
                        set: { store.setPartyAutoplayEnabled($0) }
                    ))
                    .labelsHidden()
                    .tint(colors.isDark ? Color(white: 0.45) : .black)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ReChordRowDivider(colors: colors)
            }

            ForEach(Array(store.partyMembers.enumerated()), id: \.element.id) { idx, member in
                if idx > 0 {
                    ReChordRowDivider(colors: colors)
                }
                HStack(spacing: 12) {
                    PartyMemberAvatar(name: member.name, avatarURL: member.avatarURL, colors: colors)

                    Text(member.name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)

                    if member.isHost {
                        Text("HOST")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(colors.primary, in: Capsule())
                    }

                    Spacer(minLength: 8)

                    if store.isHost && !member.isHost {
                        Button {
                            store.kickMember(member)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(member.name)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
        }

        if !store.recentActivity.isEmpty {
            ReChordSettingsGroup(header: "Recent activity", colors: colors) {
                ForEach(Array(store.recentActivity.prefix(6).enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    HStack(spacing: 10) {
                        Text(item.message)
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Text(item.timestamp, style: .time)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        }

        ReChordSettingsGroup(colors: colors) {
            Button(role: .destructive) {
                showLeavePartyConfirm = true
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 18))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(width: 22, height: 22)
                    Text("Leave party")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ReChordPalette.accentRed)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Bottom Custom Server Row (Collapsed; Never Exposes Default URL)

    private var customServerSection: some View {
        let custom = store.customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let footerText = store.inParty
            ? "Leave your current party before changing servers."
            : "Optionally connect to a self-hosted Listen Together server. Leave blank to use the built-in server."

        return ReChordSettingsGroup(
            header: "Server",
            footer: footerText,
            colors: colors
        ) {
            Button {
                showServerEditor = true
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    ReChordSettingsRow(
                        icon: "server.rack",
                        title: "Custom server",
                        subtitle: custom.isEmpty ? "Using default" : custom,
                        showChevron: !store.inParty,
                        colors: colors
                    )

                    if !custom.isEmpty {
                        PartyServerConnectionBadge(state: store.serverConnectionState, colors: colors)
                            .padding(.leading, 52)
                            .padding(.trailing, 16)
                            .padding(.bottom, 12)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(store.inParty)
            .opacity(store.inParty ? 0.55 : 1.0)
        }
    }
}
