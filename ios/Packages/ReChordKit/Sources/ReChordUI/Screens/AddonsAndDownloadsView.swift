// ReChordUI — Unified Sources screen (Android SourcesScreen.kt parity: numbered priority add-ons,
// Add addon, Import addons in bulk, inline WebDAV & SMB) & Offline Downloads library screen.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import SwiftUI

// MARK: - Unified Sources Screen (Android SourcesScreen.kt Parity)

private enum AddonEditorPresentation: Identifiable {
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
                                subtitle: "Validate and install a single open HTTP manifest URL",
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
                                subtitle: "Paste multiple addon URLs, one per line",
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
    }
}

// MARK: - Single Add-on Editor Sheet (Add / Edit / Quality / Delete)

private struct AddonEditorSheet: View {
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
                        header: "Add-on Manifest URL",
                        footer: "Enter the base URL or /manifest.json endpoint of an open HTTP ReChord add-on.",
                        topSpacing: 16,
                        colors: colors
                    ) {
                        TextField("https://addon.example.com", text: $urlInput)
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

                    if existing != nil {
                        ReChordSettingsGroup(header: "Manage", colors: colors) {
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

// MARK: - Bulk Source Import Sheet (Android BulkSourceImportDialog Parity)

public struct BulkSourceImportSheet: View {
    public let online: OnlineMusicStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var rawURLsText = ""
    @State private var isImporting = false
    @State private var progressCurrent = 0
    @State private var progressTotal = 0
    @State private var importResult: BulkAddonImportResult?
    @State private var importTask: Task<Void, Never>?

    public init(online: OnlineMusicStore) {
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var parsedCount: Int {
        OnlineMusicStore.parseBulkAddonURLs(rawURLsText).count
    }

    private var exceedsCap: Bool {
        parsedCount > OnlineMusicStore.maxBulkImportURLs
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Paste one addon URL per line. Blank lines and # comments are ignored. Sources are validated in order and duplicates are skipped automatically.")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            if rawURLsText.isEmpty {
                                Text(verbatim: "https://addon-one.example.com\nhttps://addon-two.example.com")
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.45))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 14)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $rawURLsText)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(colors.onBackground)
                                .scrollContentBackground(.hidden)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                #endif
                                .disabled(isImporting)
                                .frame(minHeight: 168)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(exceedsCap ? ReChordPalette.accentRed : colors.outline, lineWidth: 1)
                        )

                        HStack {
                            Text("\(parsedCount) \(parsedCount == 1 ? "URL" : "URLs") · Maximum \(OnlineMusicStore.maxBulkImportURLs) per import")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(exceedsCap ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 16)

                    if isImporting {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: Double(progressCurrent), total: Double(max(1, progressTotal)))
                                .tint(colors.primary)
                            Text("Checking \(progressCurrent) of \(progressTotal)…")
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .padding(.horizontal, 16)
                    }

                    if let result = importResult {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(result.failures.isEmpty ? ReChordPalette.verifiedGreen : ReChordPalette.accentRed)
                                Text(result.summaryLine)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                            }

                            if !result.failures.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(result.failures.prefix(8).enumerated()), id: \.offset) { _, failure in
                                        Text(failure)
                                            .font(.system(size: 12))
                                            .foregroundStyle(ReChordPalette.accentRed)
                                    }
                                    if result.failures.count > 8 {
                                        Text("…and \(result.failures.count - 8) more")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Bulk Import")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(importResult == nil ? "Cancel" : "Done") {
                        dismiss()
                    }
                    .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        startBulkImport()
                    }
                    .fontWeight(.semibold)
                    .disabled(isImporting || parsedCount == 0 || exceedsCap)
                }
            }
        }
        .tint(colors.primary)
        .interactiveDismissDisabled(isImporting)
        .onDisappear {
            importTask?.cancel()
            importTask = nil
        }
    }

    private func startBulkImport() {
        importTask?.cancel()
        isImporting = true
        importResult = nil
        progressCurrent = 0
        progressTotal = parsedCount
        let snapshot = rawURLsText
        importTask = Task {
            defer { isImporting = false }
            let outcome = await online.bulkImportAddons(
                rawText: snapshot,
                onProgress: { current, total in
                    guard !Task.isCancelled else { return }
                    progressCurrent = current
                    progressTotal = total
                }
            )
            guard !Task.isCancelled else { return }
            importResult = outcome
        }
    }
}

// MARK: - Standalone Add-ons Screen (Compatibility Wrapper)

public struct AddonsSettingsView: View {
    public let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showAddAddon = false
    @State private var showBulkImport = false

    public init(online: OnlineMusicStore) {
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Installed Add-ons (\(online.addons.count))", colors: colors) {
                    if online.addons.isEmpty {
                        Text("No external add-ons installed. Add a single URL or import multiple add-ons in bulk.")
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    } else {
                        ForEach(Array(online.addons.enumerated()), id: \.element.id) { idx, addon in
                            if idx > 0 {
                                ReChordRowDivider(startInset: 16, colors: colors)
                            }
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(addon.name)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                    Text(addon.baseURL)
                                        .font(.system(size: 12))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer()
                                Toggle("Enable \(addon.name)", isOn: Binding(
                                    get: { addon.enabled },
                                    set: { online.setAddonEnabled(id: addon.id, enabled: $0) }
                                ))
                                .labelsHidden()
                                .tint(colors.isDark ? Color(white: 0.45) : .black)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                    }
                    ReChordRowDivider(startInset: 16, colors: colors)
                    Button { showAddAddon = true } label: {
                        ReChordSettingsRow(icon: "plus.circle", title: "Add addon", showChevron: true, colors: colors)
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    Button { showBulkImport = true } label: {
                        ReChordSettingsRow(
                            icon: "text.badge.plus",
                            title: "Import addons in bulk",
                            subtitle: "Paste multiple addon URLs, one per line",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Music Add-ons")
        .sheet(isPresented: $showAddAddon) {
            AddonEditorSheet(online: online, existing: nil)
        }
        .sheet(isPresented: $showBulkImport) {
            BulkSourceImportSheet(online: online)
        }
    }
}

// MARK: - Offline Downloads Library

public struct DownloadsLibraryView: View {
    public let player: ReChordPlayerEngine
    public let downloads: DownloadStore
    public let online: OnlineMusicStore?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.dateAdded]
    @State private var searchQuery = ""
    @State private var infoSong: Song?
    @State private var isSelecting = false
    @State private var selectedVideoIds: Set<String> = []
    @State private var showBulkPlaylistPicker = false
    @State private var bulkToastMessage: String?

    public init(
        player: ReChordPlayerEngine,
        downloads: DownloadStore,
        online: OnlineMusicStore? = nil
    ) {
        self.player = player
        self.downloads = downloads
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var filteredSongs: [Song] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sortedSongs }
        return sortedSongs.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
                || ($0.albumName?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private var selectedSongs: [Song] {
        filteredSongs.filter { selectedVideoIds.contains($0.videoId) }
    }

    private struct ActiveDownloadEntry: Identifiable {
        let id: String
        let progress: Double
        let song: Song?
    }

    private struct FailedDownloadEntry: Identifiable {
        let id: String
        let reason: String
        let song: Song?
    }

    private var activeDownloadEntries: [ActiveDownloadEntry] {
        downloads.activeStates.compactMap { videoId, state in
            guard case .downloading(let progress) = state else { return nil }
            return ActiveDownloadEntry(
                id: videoId,
                progress: progress,
                song: downloads.trackedSongs[videoId]
            )
        }
        .sorted { ($0.song?.title ?? $0.id, $0.id) < ($1.song?.title ?? $1.id, $1.id) }
    }

    private var failedDownloadEntries: [FailedDownloadEntry] {
        downloads.activeStates.compactMap { videoId, state in
            guard case .failed(let reason) = state else { return nil }
            return FailedDownloadEntry(
                id: videoId,
                reason: reason,
                song: downloads.trackedSongs[videoId]
            )
        }
        .sorted { ($0.song?.title ?? $0.id, $0.id) < ($1.song?.title ?? $1.id, $1.id) }
    }

    private func recomputeSort() {
        let raw = downloads.allDownloadedSongs()
        let option = player.settings.downloadsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: raw, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
        let validIds = Set(sortedSongs.map(\.videoId))
        selectedVideoIds = selectedVideoIds.intersection(validIds)
    }

    public var body: some View {
        List {
            Section {
                LabeledContent("Offline Tracks", value: "\(downloads.records.count)")
                LabeledContent("Storage Used", value: ByteCountFormatter.string(fromByteCount: downloads.totalStorageBytes, countStyle: .file))
            }
            .listRowBackground(colors.surfaceVariant)

            if let bulkToastMessage {
                Section {
                    Text(bulkToastMessage)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !activeDownloadEntries.isEmpty {
                Section(ReChordL10n.string("downloading", fallback: "Downloading")) {
                    ForEach(activeDownloadEntries) { entry in
                        let pct = ReChordSafeMath.safeRoundedInt(entry.progress * 100.0, min: 0, max: 100)
                        HStack(spacing: 12) {
                            if let song = entry.song {
                                SongArtworkView(song: song, size: 40, cornerRadius: 8)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 22))
                                    .foregroundStyle(colors.primary)
                                    .frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.song?.title ?? entry.id)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                ProgressView(value: min(1.0, max(0.0, entry.progress)))
                                    .tint(colors.primary)
                                Text("\(pct)%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer(minLength: 8)
                            Button {
                                downloads.cancelDownload(videoId: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ReChordL10n.string("cancel", fallback: "Cancel"))
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !failedDownloadEntries.isEmpty {
                Section(ReChordL10n.string("failed", fallback: "Failed")) {
                    ForEach(failedDownloadEntries) { entry in
                        HStack(spacing: 12) {
                            if let song = entry.song {
                                SongArtworkView(song: song, size: 40, cornerRadius: 8)
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.song?.title ?? entry.id)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(entry.reason)
                                    .font(.caption)
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .lineLimit(3)
                            }
                            Spacer(minLength: 8)
                            if let online, let song = entry.song {
                                Button {
                                    Task { try? await online.downloadTrack(song, settings: player.settings) }
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.system(size: 20))
                                        .foregroundStyle(colors.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(ReChordL10n.string("retry", fallback: "Retry"))
                            }
                            Button {
                                downloads.dismissState(videoId: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ReChordL10n.string("cancel", fallback: "Cancel"))
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if sortedSongs.isEmpty && activeDownloadEntries.isEmpty && failedDownloadEntries.isEmpty {
                ContentUnavailableView(
                    "No Offline Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Swipe any track in Home or Search to save it for offline lossless playback.")
                )
                .listRowBackground(Color.clear)
            } else if !sortedSongs.isEmpty && filteredSongs.isEmpty {
                ContentUnavailableView(
                    "No Matching Downloads",
                    systemImage: "magnifyingglass",
                    description: Text("Try a different track, artist, or album name.")
                )
                .listRowBackground(Color.clear)
            } else if !filteredSongs.isEmpty {
                if !isSelecting {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                player.playCollection(filteredSongs, startIndex: 0, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: true))

                            Button {
                                player.playCollection(filteredSongs, startIndex: 0, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Downloaded Tracks") {
                    ForEach(Array(filteredSongs.enumerated()), id: \.offset) { index, song in
                        let isSelected = selectedVideoIds.contains(song.videoId)
                        HStack(spacing: 12) {
                            Button {
                                if isSelecting {
                                    if isSelected {
                                        selectedVideoIds.remove(song.videoId)
                                    } else {
                                        selectedVideoIds.insert(song.videoId)
                                    }
                                } else {
                                    player.playCollection(filteredSongs, startIndex: index)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    if isSelecting {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(isSelected ? colors.primary : colors.onSurfaceVariant)
                                    }
                                    SongArtworkView(song: song, size: 44, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        Text(song.artist)
                                            .font(.caption)
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    if !isSelecting {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(ReChordPalette.verifiedGreen)
                                            .font(.caption)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if !isSelecting {
                                Menu {
                                    SongActionsMenuItems(
                                        song: song,
                                        player: player,
                                        online: online,
                                        onOpenSongInfo: { infoSong = song }
                                    )
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .frame(width: 30, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .onDelete(perform: isSelecting ? nil : { offsets in
                        let visible = filteredSongs
                        for idx in offsets {
                            guard visible.indices.contains(idx) else { continue }
                            downloads.deleteDownload(videoId: visible[idx].videoId)
                        }
                    })
                }
                .listRowBackground(colors.surfaceVariant)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .searchable(text: $searchQuery, prompt: "Search Downloads")
        .navigationTitle("Downloads")
        .task(id: bulkToastMessage) {
            guard bulkToastMessage != nil else { return }
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled {
                bulkToastMessage = nil
            }
        }
        .toolbar {
            if !sortedSongs.isEmpty {
                if online != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(isSelecting ? "Done" : "Select") {
                            isSelecting.toggle()
                            if !isSelecting {
                                selectedVideoIds.removeAll()
                            }
                        }
                    }
                }
                if !isSelecting {
                    ToolbarItem(placement: .primaryAction) {
                        LibrarySortMenuButton(
                            scope: .downloads,
                            availableFields: availableSortFields,
                            selection: Binding(
                                get: { player.settings.downloadsSort },
                                set: { player.settings.downloadsSort = $0 }
                            ),
                            colors: colors
                        )
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, !selectedSongs.isEmpty, online != nil {
                HStack(spacing: 12) {
                    Text("\(selectedSongs.count) selected")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(colors.onBackground)
                    Spacer()
                    Button {
                        showBulkPlaylistPicker = true
                    } label: {
                        Label(
                            ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                            systemImage: "text.badge.plus"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(colors.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle().fill(colors.outline).frame(height: 0.5)
                }
            }
        }
        .sheet(isPresented: $showBulkPlaylistPicker) {
            if let online {
                PlaylistPickerSheet(
                    songs: selectedSongs,
                    online: online
                ) { message in
                    bulkToastMessage = message
                    isSelecting = false
                    selectedVideoIds.removeAll()
                }
            }
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .onAppear { recomputeSort() }
        .onChange(of: downloads.records.count) { _, _ in recomputeSort() }
        .onChange(of: downloads.totalStorageBytes) { _, _ in recomputeSort() }
        .onChange(of: player.settings.downloadsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}
