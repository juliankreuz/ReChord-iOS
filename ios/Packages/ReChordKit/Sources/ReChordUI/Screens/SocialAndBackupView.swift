// ReChordUI — Replay Listening Stats, Listen Together Party, ListenBrainz Scrobbling & Backup/Restore v1.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Replay / Year-in-Review Stats

public struct ReplayStatsView: View {
    public let stats: ListeningStatsStore
    public let holderName: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(stats: ListeningStatsStore, holderName: String? = nil) {
        self.stats = stats
        self.holderName = holderName
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        let summary = stats.summary
        let heroCards = summary.heroCards(
            minutesLabel: ReChordL10n.string("minutes_listened", fallback: "Minutes listened"),
            topSongLabel: ReChordL10n.string("top_song", fallback: "Top song"),
            topArtistLabel: ReChordL10n.string("top_artist", fallback: "Top artist"),
            topAlbumLabel: ReChordL10n.string("top_album", fallback: "Top album"),
            periodLabel: ReChordL10n.string("replay_period_lifetime", fallback: "Lifetime")
        )
        List {
            if !heroCards.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(heroCards) { card in
                                ReplayCreditCardView(
                                    label: card.label,
                                    value: card.value,
                                    detail: card.detail,
                                    artworkURL: card.artworkURL,
                                    holder: holderName ?? "",
                                    memberSince: summary.memberSince
                                )
                                .frame(width: 300)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                    }
                    .scrollTargetBehavior(.viewAligned)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("All-Time Replay") {
                HStack(spacing: 12) {
                    metricCard(title: "Minutes", value: "\(summary.totalMinutes)")
                    metricCard(title: "Plays", value: "\(summary.totalPlays)")
                    metricCard(title: "Months", value: "\(summary.monthCount)")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if !summary.topTracks.isEmpty {
                Section("Top Tracks") {
                    ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { idx, track in
                        HStack(spacing: 12) {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("\(track.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !summary.topArtists.isEmpty {
                Section("Top Artists") {
                    ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { idx, artist in
                        HStack {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            Text(artist.artist)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text("\(artist.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !summary.topAlbums.isEmpty {
                Section("Top Albums") {
                    ForEach(Array(summary.topAlbums.enumerated()), id: \.element.id) { idx, album in
                        HStack(spacing: 12) {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.albumName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                if let artist = album.artist, !artist.isEmpty {
                                    Text(artist)
                                        .font(.caption)
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Text("\(album.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if summary.totalPlays == 0 {
                ContentUnavailableView(
                    "Start Listening",
                    systemImage: "chart.bar.xaxis",
                    description: Text("Your local Replay statistics are computed privately on-device and included in Backup & Restore.")
                )
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("Replay")
    }

    private func metricCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(colors.onBackground)
            Text(title)
                .font(.caption)
                .foregroundStyle(colors.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }
}

// MARK: - Listen Together Party Screen (Android ListenTogetherScreen.kt + Sheets Parity)

private enum PartySheet: Identifiable {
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
        showDoneButton: Bool = false
    ) {
        self.store = store
        self.player = player
        self.avatarURL = avatarURL
        self.defaultDisplayName = defaultDisplayName
        self.initialInviteCode = initialInviteCode
        self.initialInviteServerURL = initialInviteServerURL
        self.showDoneButton = showDoneButton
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
        .task(id: initialInviteCode) {
            guard !didHandleInitialInvite,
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

    // MARK: - Top Server Health Row

    private var serverHealthSection: some View {
        ReChordSettingsGroup(topSpacing: 14, colors: colors) {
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

// MARK: - Listen Together Supporting Components

private struct PartyServerHealthRow: View {
    let health: PartyServerHealth
    let colors: ReChordColors

    private var statusTitle: String {
        switch health {
        case .unknown, .checking:
            return "Checking server…"
        case .online(let latencyMs, let isFallback):
            return isFallback
                ? "Online (fallback) · \(latencyMs) ms"
                : "Online · \(latencyMs) ms"
        case .offline:
            return "Offline"
        }
    }

    private var dotColor: Color {
        switch health {
        case .unknown, .checking:
            return colors.onSurfaceVariant
        case .online(_, let isFallback):
            return isFallback ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.20, green: 0.78, blue: 0.35)
        case .offline:
            return ReChordPalette.accentRed
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if case .checking = health {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 10, height: 10)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text("Party server")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                Text(statusTitle)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
            }

            Spacer(minLength: 8)

            Image(systemName: "arrow.clockwise")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

private struct PartyServerConnectionBadge: View {
    let state: PartyServerConnectionState
    let colors: ReChordColors

    private var text: String {
        switch state {
        case .checking:
            return "Checking custom server…"
        case .defaultOnline(let ms):
            return "Default server online · \(ms) ms"
        case .customOnline(let ms):
            return "Custom server connected · \(ms) ms"
        case .customFallback(let ms):
            return "Custom server unreachable — using fallback · \(ms) ms"
        case .offline:
            return "Server unreachable"
        }
    }

    private var tint: Color {
        switch state {
        case .checking:
            return colors.onSurfaceVariant
        case .defaultOnline, .customOnline:
            return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .customFallback:
            return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .offline:
            return ReChordPalette.accentRed
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(2)
        }
    }
}

private struct GlowingPartyAvatar: View {
    let avatarURL: URL?
    let displayName: String
    let reduceMotion: Bool
    let colors: ReChordColors

    @State private var breathing = false

    private var initial: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.primary.opacity(breathing ? 0.14 : 0.05))
                .frame(width: 118, height: 118)
                .scaleEffect(breathing ? 1.09 : 0.94)

            Circle()
                .stroke(colors.primary.opacity(breathing ? 0.28 : 0.12), lineWidth: 1.25)
                .frame(width: 96, height: 96)
                .scaleEffect(breathing ? 1.04 : 0.98)

            ZStack {
                Circle()
                    .fill(colors.surfaceVariant)
                fallbackGlyph
                if let avatarURL {
                    SongArtworkView(
                        remoteURL: avatarURL,
                        size: 78,
                        cornerRadius: 39,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false
                    )
                }
            }
            .frame(width: 78, height: 78)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(colors.outline, lineWidth: 1)
            )
        }
        .onAppear {
            guard !reduceMotion else {
                breathing = false
                return
            }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                withAnimation(.default) { breathing = false }
            }
        }
    }

    @ViewBuilder
    private var fallbackGlyph: some View {
        if !initial.isEmpty {
            Text(initial)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(colors.onBackground)
        } else {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(colors.onBackground)
        }
    }
}

private struct PartyMemberAvatar: View {
    let name: String
    let avatarURL: URL?
    let colors: ReChordColors

    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.background.opacity(0.75))
            Text(initial)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(colors.onBackground)
            if let avatarURL {
                SongArtworkView(
                    remoteURL: avatarURL,
                    size: 32,
                    cornerRadius: 16,
                    showsPlaceholderSymbol: false,
                    placeholderColor: .clear,
                    showBorder: false
                )
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(Circle())
        .overlay(Circle().stroke(colors.outline, lineWidth: 0.75))
    }
}

// MARK: - 6-Box Party Code Field (Android PartyCodeField Parity)

private struct PartyCodeField: View {
    @Binding var code: String
    let colors: ReChordColors
    @FocusState private var isFocused: Bool

    private let length = ListenTogetherStore.codeLength

    var body: some View {
        ZStack {
            TextField("", text: Binding(
                get: { code },
                set: { newValue in
                    let filtered = newValue
                        .uppercased()
                        .filter { $0.isLetter || $0.isNumber }
                    code = String(filtered.prefix(length))
                }
            ))
            .focused($isFocused)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters)
            .keyboardType(.asciiCapable)
            #endif
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)

            HStack(spacing: 8) {
                ForEach(0..<length, id: \.self) { index in
                    let chars = Array(code)
                    let char = index < chars.count ? String(chars[index]) : ""
                    let isActive = isFocused && (index == min(chars.count, length - 1))

                    Text(char)
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isActive ? colors.primary : colors.outline, lineWidth: isActive ? 1.8 : 0.9)
                        )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isFocused = true
            }
        }
        .onAppear {
            isFocused = true
        }
    }
}

// MARK: - Create Party Sheet (Android ListenTogetherSheets.kt Parity)

private struct PartySheetAvatar: View {
    let avatarURL: URL?
    let colors: ReChordColors

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.surfaceVariant)
            Image(systemName: "person.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
            if let avatarURL {
                SongArtworkView(
                    remoteURL: avatarURL,
                    size: 40,
                    cornerRadius: 20,
                    showsPlaceholderSymbol: false,
                    placeholderColor: .clear,
                    showBorder: false
                )
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
    }
}

private struct CreatePartySheet: View {
    let store: ListenTogetherStore
    let avatarURL: URL?
    let initialNickname: String
    let colors: ReChordColors
    let onCreated: () -> Void

    @State private var nickname = ""
    @State private var maxMembers = 5
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var sheetHeight: CGFloat = 350
    @State private var selectedDetent: PresentationDetent = .height(350)
    @State private var createTask: Task<Void, Never>?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                Text(ReChordL10n.string("listen_together_create", fallback: "Create a party"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)

                Text(ReChordL10n.string(
                    "listen_together_create_sheet_subtitle",
                    fallback: "Pick how you’ll show up, and how many can join."
                ))
                .font(.system(size: 14))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

                HStack(spacing: 14) {
                    PartySheetAvatar(avatarURL: avatarURL, colors: colors)

                    TextField(
                        ReChordL10n.string("listen_together_nickname_hint", fallback: "Nickname for this party"),
                        text: $nickname
                    )
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .font(.system(size: 16))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 18)
                    .frame(height: 48)
                    .background(
                        Capsule()
                            .fill(colors.surfaceVariant)
                    )
                    .onChange(of: nickname) { _, newValue in
                        if newValue.count > 80 {
                            nickname = String(newValue.prefix(80))
                        }
                        errorMessage = nil
                    }
                }
                .padding(.top, 22)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("listen_together_party_size", fallback: "Party size"))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("listen_together_party_size_subtitle", fallback: "Choose 2–10 listeners"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 4) {
                        Button {
                            maxMembers = max(2, maxMembers - 1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(maxMembers > 2 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(maxMembers <= 2)
                        .accessibilityLabel("Decrease party size")

                        Text("\(maxMembers)")
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                            .foregroundStyle(colors.onBackground)
                            .frame(minWidth: 28)

                        Button {
                            maxMembers = min(10, maxMembers + 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(maxMembers < 10 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(maxMembers >= 10)
                        .accessibilityLabel("Increase party size")
                    }
                }
                .padding(.top, 18)

                Button {
                    isCreating = true
                    errorMessage = nil
                    createTask?.cancel()
                    createTask = Task {
                        let err = await store.createParty(
                            nickname: nickname,
                            maxMembers: maxMembers,
                            avatarURL: avatarURL
                        )
                        guard !Task.isCancelled else { return }
                        isCreating = false
                        if let err {
                            errorMessage = err
                        } else {
                            onCreated()
                        }
                    }
                } label: {
                    ZStack {
                        if isCreating {
                            ProgressView()
                                .tint(colors.onPrimary)
                        } else {
                            Text(ReChordL10n.string("listen_together_create", fallback: "Create a party"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(isCreating)
                .padding(.top, 22)

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                let measured = ceil(newHeight)
                if measured > 0, abs(measured - sheetHeight) > 1 {
                    sheetHeight = measured
                    if selectedDetent != .large {
                        selectedDetent = .height(max(300, measured))
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(max(300, sheetHeight)), .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationBackground(colors.background)
        .onAppear {
            if nickname.isEmpty {
                nickname = initialNickname
            }
        }
        .onDisappear {
            createTask?.cancel()
            createTask = nil
        }
    }
}

// MARK: - Join Code Sheet

private struct JoinPartySheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors
    let onPreviewFound: (PartyPreview, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var isLookingUp = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Enter the 6-character code shared by the party host.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                PartyCodeField(code: $code, colors: colors)
                    .onChange(of: code) { _, _ in
                        errorMessage = nil
                    }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .multilineTextAlignment(.center)
                }

                Button {
                    isLookingUp = true
                    errorMessage = nil
                    Task {
                        let result = await store.previewParty(code: code)
                        isLookingUp = false
                        switch result {
                        case .success(let preview):
                            onPreviewFound(preview, nil)
                        case .failure(let error):
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isLookingUp {
                            ProgressView()
                                .tint(colors.onPrimary)
                        }
                        Text("Look up party")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(colors.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(code.count < ListenTogetherStore.codeLength || isLookingUp)
                .opacity(code.count < ListenTogetherStore.codeLength ? 0.45 : 1.0)

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Join party")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Join Confirmation Sheet

private struct JoinConfirmSheet: View {
    let store: ListenTogetherStore
    let preview: PartyPreview
    let serverOverride: String?
    let avatarURL: URL?
    let initialNickname: String
    let colors: ReChordColors
    let onJoined: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""
    @State private var isJoining = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    Text(preview.code.map(String.init).joined(separator: " "))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.onBackground)

                    Text("Hosted by \(preview.hostName)")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onBackground)

                    Text("\(preview.memberCount) of \(preview.maxMembers) listeners")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)

                    if let serverOverride = serverOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !serverOverride.isEmpty {
                        let serverLabel = URLComponents(string: serverOverride)?.host ?? serverOverride
                        HStack(spacing: 5) {
                            Image(systemName: "server.rack")
                                .font(.system(size: 11))
                            Text("Custom server: \(serverLabel)")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(colors.surface))
                        .overlay(Capsule().stroke(colors.outline.opacity(0.6), lineWidth: 0.5))
                        .padding(.top, 2)
                    }

                    if let title = preview.currentTrackTitle, !title.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.system(size: 12))
                            Text([title, preview.currentTrackArtist].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 13))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(colors.surfaceVariant)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("DISPLAY NAME")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.35)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.leading, 4)

                    TextField("Your name in the party", text: $nickname)
                        .autocorrectionDisabled()
                        .font(.system(size: 16))
                        .foregroundStyle(colors.onBackground)
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .background(Capsule().fill(colors.surfaceVariant))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                }

                if preview.isFull {
                    Text("This party is full.")
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    isJoining = true
                    errorMessage = nil
                    Task {
                        let err = await store.joinParty(
                            code: preview.code,
                            nickname: nickname,
                            serverURL: serverOverride,
                            avatarURL: avatarURL
                        )
                        isJoining = false
                        if let err {
                            errorMessage = err
                        } else {
                            onJoined()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isJoining {
                            ProgressView()
                                .tint(colors.onPrimary)
                        }
                        Text("Join party")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(colors.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(isJoining || preview.isFull)
                .opacity(preview.isFull ? 0.45 : 1.0)

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Confirm party")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            if nickname.isEmpty {
                nickname = initialNickname
            }
        }
    }
}

// MARK: - Invite Sheet (Code + Crisp CoreImage QR + ShareLink)

private struct InviteSheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var cachedQRImage: Image?
    @State private var copyResetTask: Task<Void, Never>?

    private var code: String { store.party.roomCode }
    private var inviteLink: String { store.inviteLink(for: code) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(code.map(String.init).joined(separator: " "))
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .foregroundStyle(colors.onBackground)
                    .tracking(2)
                    .padding(.top, 8)

                if let qrImage = cachedQRImage {
                    qrImage
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 184, height: 184)
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white)
                        )
                }

                Text("Friends can scan this QR code or enter the 6-character code in ReChord.")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                HStack(spacing: 10) {
                    Button {
                        copyTextToPasteboard(code)
                        copied = true
                        copyResetTask?.cancel()
                        copyResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.8))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.surfaceVariant))
                            .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)

                    ShareLink(item: inviteLink) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Invite friends")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: inviteLink) {
            cachedQRImage = PartyQRCodeGenerator.makeImage(from: inviteLink)
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }
}

// MARK: - Custom Server Editor Sheet (Android PartyServerEditor.kt Parity)

private struct PartyServerEditorSheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var statusMessage: String?
    @State private var statusIsGood = false
    @State private var isBusy = false
    @State private var showRemoveConfirm = false
    @State private var activeTask: Task<Void, Never>?

    private var hasStoredCustomServer: Bool {
        !store.customServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Point Listen Together at your own self-hosted party server. Leave empty or remove to use the built-in server.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)

                // Never prefill or show the built-in default server address here.
                TextField("https://party.example.com", text: $input)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .font(.system(size: 15))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    )
                    .onChange(of: input) { _, _ in
                        statusMessage = nil
                    }

                if let statusMessage {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusIsGood ? Color(red: 0.20, green: 0.78, blue: 0.35) : ReChordPalette.accentRed)
                            .frame(width: 8, height: 8)
                        Text(statusMessage)
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(statusIsGood ? colors.onBackground : ReChordPalette.accentRed)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        runTest()
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Test")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(colors.surfaceVariant))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        runSave()
                    } label: {
                        Text("Save")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
                }

                if hasStoredCustomServer && !store.inParty {
                    Button(role: .destructive) {
                        showRemoveConfirm = true
                    } label: {
                        Text("Remove custom server")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Custom server")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .confirmationDialog(
            "Remove custom server?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove custom server", role: .destructive) {
                isBusy = true
                statusMessage = nil
                activeTask?.cancel()
                activeTask = Task {
                    _ = await store.setCustomServerURL("")
                    guard !Task.isCancelled else { return }
                    isBusy = false
                    dismiss()
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
        .onAppear {
            input = store.customServerURL
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    private func runTest() {
        switch ListenTogetherStore.validateServerURL(input) {
        case .invalid(let msg):
            statusMessage = msg
            statusIsGood = false
        case .valid:
            isBusy = true
            statusMessage = nil
            activeTask?.cancel()
            activeTask = Task {
                let probe = await store.probeHealthWithLatency(urlString: input, timeoutSeconds: 5.0)
                guard !Task.isCancelled else { return }
                isBusy = false
                if probe.isOnline {
                    statusMessage = "Online · \(probe.latencyMs) ms"
                    statusIsGood = true
                } else {
                    statusMessage = "Offline — could not reach /healthz"
                    statusIsGood = false
                }
            }
        }
    }

    private func runSave() {
        switch ListenTogetherStore.validateServerURL(input) {
        case .invalid(let msg):
            statusMessage = msg
            statusIsGood = false
        case .valid:
            isBusy = true
            statusMessage = nil
            activeTask?.cancel()
            activeTask = Task {
                _ = await store.setCustomServerURL(input)
                guard !Task.isCancelled else { return }
                isBusy = false
                dismiss()
            }
        }
    }
}

// MARK: - Cross-Platform Helpers (QR & Pasteboard)

@MainActor
private enum PartyQRCodeGenerator {
    private static let context = CIContext()

    static func makeImage(from string: String) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage,
              let cgImage = context.createCGImage(outputImage, from: outputImage.extent) else {
            return nil
        }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cgImage))
        #elseif canImport(AppKit)
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        #else
        return nil
        #endif
    }
}

private func copyTextToPasteboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

// MARK: - ListenBrainz Scrobbling Screen

public struct ListenBrainzSettingsView: View {
    public let settings: AppSettings?
    public var onTokenChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var tokenInput = ""
    @State private var pendingCount = 0
    @State private var statusMessage: String?

    public init(settings: AppSettings? = nil, onTokenChanged: ((Bool) -> Void)? = nil) {
        self.settings = settings
        self.onTokenChanged = onTokenChanged
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: "Credentials",
                    footer: "Find your user token at listenbrainz.org/settings/. Offline listens queue automatically in a durable retry outbox.",
                    topSpacing: 16,
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        SecureField("ListenBrainz User Token", text: $tokenInput)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .font(.system(size: 15))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(colors.background.opacity(0.6))
                            )

                        Button {
                            let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                await ListenBrainzClient.shared.setToken(trimmed)
                                let hasToken = !trimmed.isEmpty
                                if hasToken {
                                    settings?.listenBrainzEnabled = true
                                } else {
                                    settings?.listenBrainzEnabled = false
                                }
                                statusMessage = hasToken
                                    ? "Token saved securely to iOS Keychain."
                                    : "Token removed."
                                onTokenChanged?(hasToken)
                            }
                        } label: {
                            Text("Save Token to Keychain")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.primary)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                }

                ReChordSettingsGroup(header: "Outbox", colors: colors) {
                    ReChordSettingsRow(
                        icon: "tray.full",
                        title: "Pending Scrobbles",
                        value: "\(pendingCount)",
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    Button {
                        Task {
                            let sent = await ListenBrainzClient.shared.flushOutbox()
                            pendingCount = await ListenBrainzClient.shared.pendingCount()
                            statusMessage = "Delivered \(sent) queued scrobble(s)."
                        }
                    } label: {
                        ReChordSettingsRow(
                            icon: "arrow.triangle.2.circlepath",
                            title: "Flush Pending Queue",
                            subtitle: pendingCount == 0 ? "All listens are up to date" : "Retry queued listens now",
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(pendingCount == 0)
                    .opacity(pendingCount == 0 ? 0.5 : 1.0)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 32)
        }
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("ListenBrainz")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            tokenInput = await ListenBrainzClient.shared.savedToken()
            pendingCount = await ListenBrainzClient.shared.pendingCount()
            onTokenChanged?(!tokenInput.isEmpty)
        }
    }
}

// MARK: - Backup & Restore (Files + iCloud Drive)

public struct ReChordBackupDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.json] }

    public var data: Data

    public init(data: Data) {
        self.data = data
    }

    public init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

public struct BackupAndRestoreView: View {
    public let settings: AppSettings
    public let stats: ListeningStatsStore
    public let player: ReChordPlayerEngine?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var exportDocument: ReChordBackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var pendingImportFile: ReChordBackupFile?
    @State private var showRestoreConfirm = false
    @State private var isReadingBackup = false
    @State private var statusMessage: String?

    public init(settings: AppSettings, stats: ListeningStatsStore, player: ReChordPlayerEngine? = nil) {
        self.settings = settings
        self.stats = stats
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        Form {
            Section {
                Button {
                    let snapshot = ReChordBackupCodec.exportSnapshot(settings: settings, stats: stats)
                    if let data = try? ReChordBackupCodec.encode(snapshot) {
                        exportDocument = ReChordBackupDocument(data: data)
                        showExporter = true
                    }
                } label: {
                    Label("Export Backup JSON (Files / iCloud Drive)", systemImage: "square.and.arrow.up")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("Import Backup JSON", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Cross-Platform Backup (v1)")
            } footer: {
                Text("Exports all preferences (excluding Keychain secrets) and on-device Replay history in ReChord Backup v1 JSON format, compatible with Android & iOS.")
            }
            .listRowBackground(colors.surfaceVariant)

            if let statusMessage {
                Section("Status") {
                    Text(statusMessage)
                        .font(.subheadline)
                }
                .listRowBackground(colors.surfaceVariant)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("Backup & Restore")
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: ReChordBackupCodec.suggestedFilename()
        ) { result in
            switch result {
            case .success(let url):
                statusMessage = "Exported backup to \(url.lastPathComponent)."
            case .failure(let error):
                statusMessage = "Export failed: \(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            isReadingBackup = true
            statusMessage = "Reading backup file…"
            Task {
                let decodeOutcome: Result<ReChordBackupFile, Error> = await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let maxBackupBytes = 32 * 1024 * 1024
                        if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                           fileSize > maxBackupBytes {
                            throw BackupError.invalidFormat
                        }
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: maxBackupBytes + 1) ?? Data()
                        guard !data.isEmpty, data.count <= maxBackupBytes else {
                            throw BackupError.invalidFormat
                        }
                        let decoded = try ReChordBackupCodec.decode(data)
                        return .success(decoded)
                    } catch {
                        return .failure(error)
                    }
                }.value

                isReadingBackup = false
                switch decodeOutcome {
                case .success(let decoded):
                    pendingImportFile = decoded
                    showRestoreConfirm = true
                    statusMessage = nil
                case .failure(let error):
                    statusMessage = "Import rejected: \(error.localizedDescription)"
                }
            }
        }
        .confirmationDialog(
            "Restore ReChord Backup?",
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible,
            presenting: pendingImportFile
        ) { file in
            Button("Merge Listening History & Restore Settings") {
                applyBackup(file, mode: .merge)
            }
            Button("Replace Listening History & Restore Settings", role: .destructive) {
                applyBackup(file, mode: .replace)
            }
            Button("Cancel", role: .cancel) {
                pendingImportFile = nil
            }
        } message: { file in
            Text("Backup from \(file.versionName) (\(file.exportedAt)) contains \(file.settings.count) settings and \(file.listening.count) Replay month(s). Settings will be updated; choose whether to merge or replace your listening history.")
        }
    }

    @MainActor
    private func applyBackup(_ file: ReChordBackupFile, mode: BackupListeningRestoreMode) {
        let summary = ReChordBackupCodec.apply(file, to: settings, stats: stats, listeningMode: mode)
        pendingImportFile = nil
        player?.syncDspSettings()
        let cacheLimitMb = settings.maxArtworkCacheMb
        let dnsMode = settings.secureDnsMode
        let dnsCustomUrl = settings.secureDnsCustomUrl
        Task {
            await ArtworkCache.shared.updateDiskCacheLimit(megabytes: cacheLimitMb)
            _ = await SecureDnsManager.shared.applyAsync(mode: dnsMode, customUrl: dnsCustomUrl)
        }
        let actionVerb = mode == .merge ? "Merged" : "Replaced"
        statusMessage = "Restored \(summary.settingsCount) settings & \(actionVerb.lowercased()) \(summary.months) Replay month(s) from \(summary.versionName)."
    }
}
