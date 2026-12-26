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
    @State private var showWebDAVSheet = false
    @State private var showSMBSheet = false
    @State private var showJellyfinConnectSheet = false
    @State private var showQobuzSheet = false
    @State private var showJioSaavnConfirm = false
    @State private var confirmDisconnectWebDAV = false
    @State private var confirmDisconnectSMB = false
    @State private var confirmDisconnectJellyfin = false
    @State private var webdavTestBusy = false
    @State private var webdavTestResult: (ok: Bool, text: String)?
    @State private var webdavTestGen = 0
    @State private var smbTestBusy = false
    @State private var smbTestResult: (ok: Bool, text: String)?
    @State private var smbTestGen = 0
    @State private var jellyfinTestBusy = false
    @State private var jellyfinTestResult: (ok: Bool, text: String)?
    @State private var jellyfinTestGen = 0
    @State private var openRemoteLibrariesForSMB = false
    @State private var pendingOpenRemoteLibrariesForSMB = false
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

    private var primaryWebDAV: RemoteServerConfig? {
        remoteLibraries.primaryWebDAV
    }

    private var primarySMB: RemoteServerConfig? {
        remoteLibraries.primarySMB
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if player.settings.appMode == .onlineAndLocal {
                    // 1. Audio sources (Android SourcesScreen.kt exact priority group)
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("audio_sources", fallback: "Audio sources"),
                        footer: ReChordL10n.string(
                            "audio_sources_footer",
                            fallback: "ReChord tries enabled sources from top to bottom before falling back to YouTube Music."
                        ),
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

                        // JioSaavn (disabled by default; turning on requires confirmation alert)
                        HStack(spacing: 12) {
                            priorityBadge(
                                number: online.addons.count + 2,
                                active: player.settings.jioSaavnEnabled
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("JioSaavn")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Text(ReChordL10n.string(
                                    "jiosaavn_mismatch_warning",
                                    fallback: "May match the wrong version of a song. Enable at your own risk."
                                ))
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            Toggle(
                                ReChordL10n.string("enable_jiosaavn", fallback: "Enable JioSaavn"),
                                isOn: Binding(
                                    get: { player.settings.jioSaavnEnabled },
                                    set: { newValue in
                                        if newValue && !player.settings.jioSaavnEnabled {
                                            showJioSaavnConfirm = true
                                        } else {
                                            player.settings.jioSaavnEnabled = newValue
                                        }
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(colors.isDark ? Color(white: 0.45) : .black)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        ReChordRowDivider(startInset: 54, colors: colors)

                        // Fixed YouTube Music fallback at bottom (no switch)
                        HStack(spacing: 12) {
                            priorityBadge(number: online.addons.count + 3, active: true)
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
                                title: ReChordL10n.string("add_addon", fallback: "Add addon"),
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
                                title: ReChordL10n.string("import_addons_bulk", fallback: "Import addons in bulk"),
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
                }

                // 2. WebDAV (Android RemoteLibrarySection order: WebDAV -> SMB -> Jellyfin)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("webdav", fallback: "WebDAV"),
                    footer: ReChordL10n.string(
                        "webdav_description",
                        fallback: "Point ReChord at a WebDAV music folder — your Nextcloud Music directory or any server speaking WebDAV."
                    ),
                    colors: colors
                ) {
                    Button {
                        showWebDAVSheet = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "globe",
                            title: primaryWebDAV?.name ?? ReChordL10n.string("webdav", fallback: "WebDAV"),
                            subtitle: primaryWebDAV.map { cfg in
                                cfg.username.isEmpty ? cfg.baseURL : "\(cfg.username) · \(cfg.baseURL)"
                            } ?? ReChordL10n.string("webdav_not_configured", fallback: "Connect a server under Sources"),
                            value: primaryWebDAV != nil ? ReChordL10n.string("connected", fallback: "Connected") : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    if let cfg = primaryWebDAV {
                        ReChordRowDivider(colors: colors)
                        Button {
                            testPrimaryWebDAV(cfg)
                        } label: {
                            HStack(spacing: 12) {
                                ReChordSettingsRow(
                                    icon: "checkmark.shield",
                                    title: ReChordL10n.string("test_connection", fallback: "Test connection"),
                                    subtitle: webdavTestResult?.text,
                                    colors: colors
                                )
                                if webdavTestBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                        .padding(.trailing, 16)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(webdavTestBusy)

                        ReChordRowDivider(colors: colors)
                        NavigationLink {
                            RemoteLibrariesView(store: remoteLibraries, player: player)
                        } label: {
                            ReChordSettingsRow(
                                icon: "music.note.list",
                                title: ReChordL10n.string("webdav_subtitle", fallback: "Music on your server"),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ReChordRowDivider(colors: colors)
                        Button(role: .destructive) {
                            confirmDisconnectWebDAV = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 24)
                                Text(ReChordL10n.string("webdav_disconnect", fallback: "Disconnect"))
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 3. SMB (Android RemoteLibrarySection order)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("smb", fallback: "SMB"),
                    footer: ReChordL10n.string(
                        "smb_description",
                        fallback: "Point ReChord at a shared music folder — a NAS or Windows share speaking SMB."
                    ),
                    colors: colors
                ) {
                    Button {
                        showSMBSheet = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "externaldrive.connected.to.line.below",
                            title: primarySMB?.name ?? ReChordL10n.string("smb", fallback: "SMB"),
                            subtitle: primarySMB.map { cfg in
                                let pathPart = cfg.smbBasePath.isEmpty ? cfg.smbShare : "\(cfg.smbShare)/\(cfg.smbBasePath)"
                                return pathPart.isEmpty ? cfg.baseURL : "\(cfg.baseURL)/\(pathPart)"
                            } ?? ReChordL10n.string("smb_not_configured", fallback: "Connect a share under Sources"),
                            value: primarySMB != nil ? ReChordL10n.string("connected", fallback: "Connected") : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    if let cfg = primarySMB {
                        ReChordRowDivider(colors: colors)
                        Button {
                            testPrimarySMB(cfg)
                        } label: {
                            HStack(spacing: 12) {
                                ReChordSettingsRow(
                                    icon: "checkmark.shield",
                                    title: ReChordL10n.string("test_connection", fallback: "Test connection"),
                                    subtitle: smbTestResult?.text,
                                    colors: colors
                                )
                                if smbTestBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                        .padding(.trailing, 16)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(smbTestBusy)

                        ReChordRowDivider(colors: colors)
                        NavigationLink {
                            RemoteLibrariesView(store: remoteLibraries, player: player)
                        } label: {
                            ReChordSettingsRow(
                                icon: "folder",
                                title: ReChordL10n.string("smb_subtitle", fallback: "Music on a file share"),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ReChordRowDivider(colors: colors)
                        Button(role: .destructive) {
                            confirmDisconnectSMB = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 24)
                                Text(ReChordL10n.string("smb_disconnect", fallback: "Disconnect"))
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 4. Jellyfin (Android RemoteLibrarySection order)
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
                                : ReChordL10n.string("jellyfin", fallback: "Jellyfin"),
                            subtitle: jellyfin.isConfigured
                                ? "\(jellyfin.username) · \(jellyfin.serverURL)"
                                : ReChordL10n.string("jellyfin_not_configured", fallback: "Connect a server under Sources"),
                            value: jellyfin.isConfigured ? ReChordL10n.string("connected", fallback: "Connected") : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    if jellyfin.isConfigured {
                        ReChordRowDivider(colors: colors)
                        Button {
                            testPrimaryJellyfin()
                        } label: {
                            HStack(spacing: 12) {
                                ReChordSettingsRow(
                                    icon: "checkmark.shield",
                                    title: ReChordL10n.string("test_connection", fallback: "Test connection"),
                                    subtitle: jellyfinTestResult?.text,
                                    colors: colors
                                )
                                if jellyfinTestBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                        .padding(.trailing, 16)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(jellyfinTestBusy)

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

                        ReChordRowDivider(colors: colors)
                        Button(role: .destructive) {
                            confirmDisconnectJellyfin = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 24)
                                Text(ReChordL10n.string("jellyfin_disconnect", fallback: "Disconnect"))
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 5. Source matching (hidden in Local Only, matching Android SourcesScreen.kt)
                if player.settings.appMode == .onlineAndLocal {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("source_matching", fallback: "Source matching"),
                        footer: ReChordL10n.string(
                            "upgrade_length_slack_footer",
                            fallback: "Allow up to this many seconds of track length difference when matching an addon upgrade."
                        ),
                        colors: colors
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(ReChordL10n.string("upgrade_length_slack", fallback: "Upgrade length slack"))
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                Text("\(player.settings.sourceUpgradeSlackSeconds) s")
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(player.settings.sourceUpgradeSlackSeconds) },
                                    set: { player.settings.sourceUpgradeSlackSeconds = Int($0.rounded()) }
                                ),
                                in: 0...30,
                                step: 1
                            )
                            .tint(colors.primary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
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
        .navigationTitle(ReChordL10n.string("source", fallback: "Sources"))
        .navigationDestination(isPresented: $openRemoteLibrariesForSMB) {
            RemoteLibrariesView(store: remoteLibraries, player: player)
        }
        .sheet(item: $editorPresentation) { presentation in
            AddonEditorSheet(online: online, existing: presentation.existing)
        }
        .sheet(isPresented: $showBulkImportSheet) {
            BulkSourceImportSheet(online: online)
        }
        .sheet(isPresented: $showWebDAVSheet) {
            WebDAVConnectSheet(store: remoteLibraries) {
                webdavTestGen &+= 1
                webdavTestBusy = false
                webdavTestResult = nil
            }
            .environment(\.rechordThemePreference, themePreference)
        }
        .sheet(
            isPresented: $showSMBSheet,
            onDismiss: {
                if pendingOpenRemoteLibrariesForSMB {
                    pendingOpenRemoteLibrariesForSMB = false
                    openRemoteLibrariesForSMB = true
                }
            }
        ) {
            SMBConnectSheet(
                store: remoteLibraries,
                onSaved: {
                    smbTestGen &+= 1
                    smbTestBusy = false
                    smbTestResult = nil
                },
                onOpenFilesShare: {
                    pendingOpenRemoteLibrariesForSMB = true
                }
            )
            .environment(\.rechordThemePreference, themePreference)
        }
        .sheet(isPresented: $showJellyfinConnectSheet) {
            JellyfinAccountConnectSheet(store: jellyfin) {
                jellyfinTestGen &+= 1
                jellyfinTestBusy = false
                jellyfinTestResult = nil
            }
            .environment(\.rechordThemePreference, themePreference)
        }
        .sheet(isPresented: $showQobuzSheet) {
            QobuzSignInSheet(store: online.qobuz) {
                player.settings.qobuzEnabled = true
                online.qobuzEnabled = true
            }
            .environment(\.rechordThemePreference, themePreference)
        }
        .alert(
            ReChordL10n.string("enable_jiosaavn", fallback: "Enable JioSaavn?"),
            isPresented: $showJioSaavnConfirm
        ) {
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            Button(ReChordL10n.string("enable", fallback: "Enable")) {
                player.settings.jioSaavnEnabled = true
            }
        } message: {
            Text(ReChordL10n.string(
                "jiosaavn_mismatch_warning",
                fallback: "May match the wrong version of a song. Enable at your own risk."
            ))
        }
        .alert(
            ReChordL10n.string("webdav_disconnect", fallback: "Disconnect"),
            isPresented: $confirmDisconnectWebDAV
        ) {
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            Button(ReChordL10n.string("webdav_disconnect", fallback: "Disconnect"), role: .destructive) {
                webdavTestGen &+= 1
                webdavTestBusy = false
                webdavTestResult = nil
                remoteLibraries.disconnectWebDAV()
            }
        } message: {
            Text(ReChordL10n.string(
                "disconnect_server_confirm",
                fallback: "Remove saved server details and credentials from this device?"
            ))
        }
        .alert(
            ReChordL10n.string("smb_disconnect", fallback: "Disconnect"),
            isPresented: $confirmDisconnectSMB
        ) {
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            Button(ReChordL10n.string("smb_disconnect", fallback: "Disconnect"), role: .destructive) {
                smbTestGen &+= 1
                smbTestBusy = false
                smbTestResult = nil
                remoteLibraries.disconnectSMB()
            }
        } message: {
            Text(ReChordL10n.string(
                "disconnect_server_confirm",
                fallback: "Remove saved server details and credentials from this device?"
            ))
        }
        .alert(
            ReChordL10n.string("jellyfin_disconnect", fallback: "Disconnect"),
            isPresented: $confirmDisconnectJellyfin
        ) {
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            Button(ReChordL10n.string("jellyfin_disconnect", fallback: "Disconnect"), role: .destructive) {
                jellyfinTestGen &+= 1
                jellyfinTestBusy = false
                jellyfinTestResult = nil
                Task { @MainActor in
                    await jellyfin.disconnect()
                }
            }
        } message: {
            Text(ReChordL10n.string(
                "disconnect_server_confirm",
                fallback: "Remove saved server details and credentials from this device?"
            ))
        }
    }

    private func testPrimaryWebDAV(_ cfg: RemoteServerConfig) {
        webdavTestGen &+= 1
        let gen = webdavTestGen
        webdavTestBusy = true
        let pass = remoteLibraries.password(for: cfg)
        Task { @MainActor in
            let result = await WebDAVClient.shared.testConnection(
                urlString: cfg.baseURL,
                username: cfg.username,
                password: pass
            )
            guard gen == webdavTestGen else { return }
            webdavTestBusy = false
            switch result {
            case .success(let summary):
                webdavTestResult = (true, summary)
            case .failure(let error):
                webdavTestResult = (false, error.localizedDescription)
            }
        }
    }

    private func testPrimarySMB(_ cfg: RemoteServerConfig) {
        smbTestGen &+= 1
        let gen = smbTestGen
        smbTestBusy = true
        Task { @MainActor in
            let result = await SMBConnectionTester.testConnection(
                host: cfg.baseURL,
                share: cfg.smbShare.isEmpty ? cfg.name : cfg.smbShare
            )
            guard gen == smbTestGen else { return }
            smbTestBusy = false
            switch result {
            case .success(let summary):
                smbTestResult = (true, summary)
            case .failure(let error):
                smbTestResult = (false, error.localizedDescription)
            }
        }
    }

    private func testPrimaryJellyfin() {
        jellyfinTestGen &+= 1
        let gen = jellyfinTestGen
        jellyfinTestBusy = true
        Task { @MainActor in
            let result = await jellyfin.checkSavedConnection()
            guard gen == jellyfinTestGen else { return }
            jellyfinTestBusy = false
            switch result {
            case .success(let name):
                let label: String
                if let name, !name.isEmpty {
                    label = "Connected · \(name)"
                } else {
                    label = ReChordL10n.string("connected", fallback: "Connected")
                }
                jellyfinTestResult = (true, label)
            case .failure(let error):
                jellyfinTestResult = (false, error.localizedDescription)
            }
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
