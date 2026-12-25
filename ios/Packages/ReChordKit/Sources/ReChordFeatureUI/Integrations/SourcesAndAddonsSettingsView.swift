// Unified Sources & Add-on Editor views (Android SourcesScreen.kt parity).
import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Unified Sources Screen (Android SourcesScreen.kt Parity)

enum AddonEditorPresentation: Identifiable {
    case add
    case edit(AddonConfig)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let addon): "edit-\(addon.id)"
        }
    }

    var existing: AddonConfig? {
        switch self {
        case .add: nil
        case .edit(let addon): addon
        }
    }
}

public struct SourcesSettingsView: View {
    public let online: OnlineMusicStore
    public let remoteLibraries: RemoteLibraryStore
    public let jellyfin: JellyfinStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var editorPresentation: AddonEditorPresentation?
    @State private var showBulkImportSheet = false
    @State private var showJellyfinConnectSheet = false
    @State private var showQobuzSheet = false
    @State private var copiedNotice: String?
    @State private var copiedNoticeTask: Task<Void, Never>?

    public init(
        online: OnlineMusicStore,
        remoteLibraries: RemoteLibraryStore,
        jellyfin: JellyfinStore,
        player: ReChordPlayerEngine
    ) {
        self.online = online
        self.remoteLibraries = remoteLibraries
        self.jellyfin = jellyfin
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var webdavServers: [RemoteServerConfig] {
        remoteLibraries.servers.filter { $0.kind == .webdav }
    }

    private var smbServers: [RemoteServerConfig] {
        remoteLibraries.servers.filter { $0.kind == .smb }
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if player.settings.appMode == .onlineAndLocal {
                    // Priority-ordered online sources + Add addon + Import addons in bulk
                    ReChordSettingsGroup(
                        header: "Audio Sources & Priority",
                        footer: "When resolving a track, ReChord checks Qobuz (if signed in) and enabled add-ons from top to bottom before falling back to YouTube Music.",
                        topSpacing: 16,
                        colors: colors
                    ) {
                        qobuzPriorityRow

                        ReChordRowDivider(startInset: 54, colors: colors)

                        ForEach(Array(online.addons.enumerated()), id: \.element.id) { index, addon in
                            if index > 0 {
                                ReChordRowDivider(startInset: 54, colors: colors)
                            }
                            addonPriorityRow(addon: addon, index: index)
                        }

                        if !online.addons.isEmpty {
                            ReChordRowDivider(startInset: 54, colors: colors)
                        }

                        // Fixed YouTube Music built-in row at bottom of ranked priority list
                        HStack(spacing: 12) {
                            priorityBadge(number: online.addons.count + 2, active: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("YouTube Music")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Text("Built-in catalog fallback")
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer(minLength: 8)
                            Text("Built-in")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(colors.outline.opacity(0.6), in: Capsule())
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        ReChordRowDivider(startInset: 16, colors: colors)

                        Button {
                            editorPresentation = .add
                        } label: {
                            ReChordSettingsRow(
                                icon: "plus.circle",
                                title: "Add addon",
                                subtitle: ReChordL10n.string(
                                    "addon_add_subtitle",
                                    fallback: "Install via manifest URL, share link, or share code"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ReChordRowDivider(colors: colors)

                        Button {
                            showBulkImportSheet = true
                        } label: {
                            ReChordSettingsRow(
                                icon: "text.badge.plus",
                                title: "Import addons in bulk",
                                subtitle: ReChordL10n.string(
                                    "addon_bulk_subtitle",
                                    fallback: "Paste URLs, share links, or share codes, one per line"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // Built-in JioSaavn catalog toggle (matching Android SourcesScreen.kt)
                    ReChordSettingsGroup(
                        header: "Built-In Catalogs",
                        colors: colors
                    ) {
                        ReChordSettingsToggleRow(
                            icon: "waveform",
                            title: "JioSaavn",
                            subtitle: "May match the wrong version of a song. Enable at your own risk.",
                            isOn: Binding(
                                get: { player.settings.jioSaavnEnabled },
                                set: { player.settings.jioSaavnEnabled = $0 }
                            ),
                            colors: colors
                        )
                    }
                }

                // Inline Jellyfin section (v1.32.0 parity)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("jellyfin", fallback: "Jellyfin"),
                    footer: ReChordL10n.string(
                        "jellyfin_description",
                        fallback: "Connect ReChord to your Jellyfin server to browse and stream your original audio files directly."
                    ),
                    colors: colors
                ) {
                    Button {
                        showJellyfinConnectSheet = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "server.rack",
                            title: jellyfin.isConfigured
                                ? jellyfin.displayServerName
                                : ReChordL10n.string("sign_in", fallback: "Sign in"),
                            subtitle: jellyfin.isConfigured
                                ? "\(jellyfin.username) · \(jellyfin.serverURL)"
                                : ReChordL10n.string("not_connected", fallback: "Not connected"),
                            value: jellyfin.isConfigured ? ReChordL10n.string("connected", fallback: "Connected") : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    if jellyfin.isConfigured {
                        ReChordRowDivider(colors: colors)
                        NavigationLink {
                            JellyfinLibraryView(store: jellyfin, player: player, online: online)
                        } label: {
                            ReChordSettingsRow(
                                icon: "music.note.list",
                                title: ReChordL10n.string("jellyfin_subtitle", fallback: "Music on your Jellyfin server"),
                                value: jellyfin.songs.isEmpty ? nil : "\(jellyfin.songs.count)",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Inline WebDAV section
                ReChordSettingsGroup(
                    header: "WebDAV",
                    footer: "Stream lossless and hi-res folders directly from Nextcloud, OwnCloud, or any HTTP/HTTPS WebDAV server.",
                    colors: colors
                ) {
                    NavigationLink {
                        RemoteLibrariesView(store: remoteLibraries, player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "globe",
                            title: "WebDAV Servers",
                            subtitle: webdavServers.isEmpty
                                ? "Connect a WebDAV library"
                                : webdavServers.map(\.name).joined(separator: " · "),
                            value: "\(webdavServers.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Inline SMB section
                ReChordSettingsGroup(
                    header: "SMB",
                    footer: "Add NAS shares here or mount SMBv3 shares in the Apple Files app for native kernel-accelerated streaming.",
                    colors: colors
                ) {
                    NavigationLink {
                        RemoteLibrariesView(store: remoteLibraries, player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "externaldrive.connected.to.line.below",
                            title: "SMB Network Shares",
                            subtitle: smbServers.isEmpty
                                ? "Connect a local NAS share"
                                : smbServers.map(\.name).joined(separator: " · "),
                            value: "\(smbServers.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 28)
        }
        .background(colors.background.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let notice = copiedNotice {
                Text(notice)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(colors.onPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(colors.primary, in: Capsule())
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onDisappear {
            copiedNoticeTask?.cancel()
            copiedNoticeTask = nil
            copiedNotice = nil
        }
        .navigationTitle("Sources")
        .sheet(item: $editorPresentation) { presentation in
            AddonEditorSheet(online: online, existing: presentation.existing)
        }
        .sheet(isPresented: $showBulkImportSheet) {
            BulkSourceImportSheet(online: online)
        }
        .sheet(isPresented: $showJellyfinConnectSheet) {
            JellyfinConnectSheet(store: jellyfin)
                .environment(\.rechordThemePreference, themePreference)
        }
        .sheet(isPresented: $showQobuzSheet) {
            QobuzSignInSheet(store: online.qobuz) {
                player.settings.qobuzEnabled = true
                online.qobuzEnabled = true
            }
            .environment(\.rechordThemePreference, themePreference)
        }
    }

    private var qobuzPriorityRow: some View {
        let qobuz = online.qobuz
        let active = qobuz.isSignedIn && qobuz.canStream && player.settings.qobuzEnabled
        let subtitle: String = {
            if !qobuz.isSignedIn {
                return ReChordL10n.string("qobuz_sign_in_prompt", fallback: "Sign in with your Qobuz account for Hi-Res FLAC")
            }
            if !qobuz.canStream {
                return ReChordL10n.string("qobuz_no_subscription_short", fallback: "No active streaming subscription")
            }
            let name = qobuz.displayName.isEmpty ? "Qobuz" : qobuz.displayName
            if let sub = qobuz.subscriptionLabel, !sub.isEmpty {
                return "\(name) · \(sub)"
            }
            return name
        }()

        return HStack(spacing: 12) {
            Button {
                showQobuzSheet = true
            } label: {
                HStack(spacing: 12) {
                    priorityBadge(number: 1, active: active)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(ReChordL10n.string("qobuz_account_title", fallback: "Qobuz"))
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            if qobuz.isSignedIn {
                                Text(qobuz.preferredQuality.shortBadge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(colors.outline.opacity(0.6), in: Capsule())
                            }
                        }
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("Enable Qobuz", isOn: Binding(
                get: { qobuz.isSignedIn && player.settings.qobuzEnabled },
                set: { newValue in
                    if newValue && !qobuz.isSignedIn {
                        showQobuzSheet = true
                    } else {
                        player.settings.qobuzEnabled = newValue
                        online.qobuzEnabled = newValue
                    }
                }
            ))
            .labelsHidden()
            .tint(colors.isDark ? Color(white: 0.45) : .black)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .opacity(active || !qobuz.isSignedIn ? 1.0 : 0.58)
    }

    private func priorityBadge(number: Int, active: Bool) -> some View {
        Text("\(number)")
            .font(.system(size: 13, weight: .bold).monospacedDigit())
            .foregroundStyle(active ? colors.onPrimary : colors.onSurfaceVariant)
            .frame(width: 26, height: 26)
            .background(
                Circle().fill(active ? colors.primary : colors.outline.opacity(0.6))
            )
    }

    private func addonPriorityRow(addon: AddonConfig, index: Int) -> some View {
        HStack(spacing: 12) {
            Button {
                editorPresentation = .edit(addon)
            } label: {
                HStack(spacing: 12) {
                    priorityBadge(number: index + 2, active: addon.enabled)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(addon.name)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            if let quality = addon.preferredQuality, !quality.isEmpty {
                                Text(quality.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(colors.outline.opacity(0.6), in: Capsule())
                            }
                        }
                        Text(addon.baseURL)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Priority reorder arrows when 2+ addons are installed
            if online.addons.count > 1 {
                HStack(spacing: 2) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            online.moveAddon(fromIndex: index, toIndex: index - 1)
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(index > 0 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.3))
                            .frame(minWidth: 40, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    .accessibilityLabel("Move \(addon.name) up")

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            online.moveAddon(fromIndex: index, toIndex: index + 1)
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(index < online.addons.count - 1 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.3))
                            .frame(minWidth: 40, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= online.addons.count - 1)
                    .accessibilityLabel("Move \(addon.name) down")
                }
            }

            Toggle("Enable \(addon.name)", isOn: Binding(
                get: { addon.enabled },
                set: { online.setAddonEnabled(id: addon.id, enabled: $0) }
            ))
            .labelsHidden()
            .tint(colors.isDark ? Color(white: 0.45) : .black)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .opacity(addon.enabled ? 1.0 : 0.58)
        .contextMenu {
            Button {
                let shareLink = AddonUrlCodec.encodeShareLink(addon.baseURL)
                if !shareLink.isEmpty {
                    copyTextToPasteboard(shareLink)
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    showCopiedNotice(ReChordL10n.string("addon_share_link_copied", fallback: "Add-on share link copied"))
                }
            } label: {
                Label(
                    ReChordL10n.string("copy_addon_share_link", fallback: "Copy share link"),
                    systemImage: "link"
                )
            }
            Button {
                editorPresentation = .edit(addon)
            } label: {
                Label(ReChordL10n.string("edit", fallback: "Edit"), systemImage: "pencil")
            }
        }
    }

    private func showCopiedNotice(_ message: String) {
        copiedNoticeTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            copiedNotice = message
        }
        copiedNoticeTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                copiedNotice = nil
            }
        }
    }
}

// MARK: - Single Add-on Editor Sheet (Add / Edit / Quality / Delete)

struct AddonEditorSheet: View {
    let online: OnlineMusicStore
    let existing: AddonConfig?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var urlInput: String
    @State private var qualityInput: String
    @State private var isTesting = false
    @State private var statusError: String?
    @State private var showRemoveConfirm = false
    @State private var copiedShareLink = false
    @State private var saveTask: Task<Void, Never>?

    private let qualityOptions: [(id: String, label: String)] = [
        ("", "Auto (Best Available)"),
        ("hires", "Hi-Res Lossless"),
        ("lossless", "Lossless (FLAC)"),
        ("high", "High (320 kbps)"),
    ]

    init(online: OnlineMusicStore, existing: AddonConfig?) {
        self.online = online
        self.existing = existing
        _urlInput = State(initialValue: existing?.baseURL ?? "")
        _qualityInput = State(initialValue: existing?.preferredQuality ?? "")
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("addon_url_header", fallback: "Add-on URL or Share Code"),
                        footer: ReChordL10n.string(
                            "addon_url_footer",
                            fallback: "Enter a manifest URL, rechord-addon:// share link, share code, or JSON payload."
                        ),
                        topSpacing: 16,
                        colors: colors
                    ) {
                        TextField("https://addon.example.com or rechord-addon://…", text: $urlInput)
                            .font(.system(size: 15))
                            .foregroundStyle(colors.onBackground)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)

                        if let statusError {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            Text(statusError)
                                .font(.system(size: 13))
                                .foregroundStyle(ReChordPalette.accentRed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                        }
                    }

                    ReChordSettingsGroup(header: "Preferred Quality Tier", colors: colors) {
                        ForEach(Array(qualityOptions.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                ReChordRowDivider(startInset: 16, colors: colors)
                            }
                            Button {
                                qualityInput = item.id
                            } label: {
                                HStack {
                                    Text(item.label)
                                        .font(.system(size: 16))
                                        .foregroundStyle(colors.onBackground)
                                    Spacer()
                                    if qualityInput == item.id {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(colors.primary)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let existing {
                        ReChordSettingsGroup(header: "Manage", colors: colors) {
                            Button {
                                let shareLink = AddonUrlCodec.encodeShareLink(existing.baseURL)
                                if !shareLink.isEmpty {
                                    copyTextToPasteboard(shareLink)
                                    copiedShareLink = true
                                }
                            } label: {
                                ReChordSettingsRow(
                                    icon: copiedShareLink ? "checkmark" : "link",
                                    title: copiedShareLink
                                        ? ReChordL10n.string("addon_share_link_copied", fallback: "Add-on share link copied")
                                        : ReChordL10n.string("copy_addon_share_link", fallback: "Copy share link"),
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)

                            ReChordRowDivider(startInset: 16, colors: colors)

                            Button {
                                showRemoveConfirm = true
                            } label: {
                                Text("Remove Add-on")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(existing?.name ?? "Add Addon")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        validateAndSave()
                    } label: {
                        if isTesting {
                            ProgressView()
                        } else {
                            Text(existing == nil ? "Add" : "Save")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting)
                }
            }
        }
        .tint(colors.primary)
        .confirmationDialog(
            "Remove Add-on?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            if let existing {
                Button("Remove Add-on", role: .destructive) {
                    online.removeAddon(id: existing.id)
                    dismiss()
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
        }
    }

    private func validateAndSave() {
        isTesting = true
        statusError = nil
        let candidate = urlInput
        let replacingId = existing?.id
        let preferredQuality = qualityInput.isEmpty ? nil : qualityInput
        saveTask?.cancel()
        saveTask = Task {
            defer { isTesting = false }
            do {
                var config = try await online.testAddon(rawURL: candidate)
                guard !Task.isCancelled else { return }
                config.preferredQuality = preferredQuality
                online.upsertAddon(
                    config,
                    replacingId: replacingId,
                    preservePreferredQuality: false
                )
                dismiss()
            } catch {
                if !Task.isCancelled {
                    statusError = error.localizedDescription
                }
            }
        }
    }
}
