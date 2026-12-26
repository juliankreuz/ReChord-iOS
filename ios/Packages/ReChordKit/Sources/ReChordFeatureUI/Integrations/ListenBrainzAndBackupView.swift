// ListenBrainz scrobbling settings & ReChord Backup/Restore (Files + iCloud Drive).
import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - ListenBrainz Scrobbling Screen

public struct ListenBrainzSettingsView: View {
    public let settings: AppSettings?
    public var onTokenChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var tokenInput = ""
    @State private var hasSavedToken = false
    @State private var verifiedUsername: String?
    @State private var isValidating = false
    @State private var pendingCount = 0
    @State private var statusMessage: String?
    @State private var isErrorStatus = false
    @State private var showDisconnectConfirm = false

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
                    header: ReChordL10n.string("listenbrainz_token", fallback: "ListenBrainz token"),
                    footer: ReChordL10n.string(
                        "listenbrainz_token_description",
                        fallback: "Paste your ListenBrainz user token to enable scrobbling."
                    ),
                    topSpacing: 16,
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let verifiedUsername, !verifiedUsername.isEmpty, hasSavedToken {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.primary)
                                Text(ReChordL10n.string("connected", fallback: "Connected") + " · @\(verifiedUsername)")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                            }
                        }

                        SecureField(
                            ReChordL10n.string("listenbrainz_token", fallback: "ListenBrainz token"),
                            text: $tokenInput
                        )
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
                            saveAndValidateToken()
                        } label: {
                            HStack(spacing: 8) {
                                if isValidating {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(colors.onPrimary)
                                }
                                Text(ReChordL10n.string("save", fallback: "Save"))
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(colors.primary)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isValidating)
                    }
                    .padding(16)
                }

                if let settings, hasSavedToken {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("scrobbling", fallback: "Scrobbling"),
                        colors: colors
                    ) {
                        ReChordSettingsToggleRow(
                            icon: "cloud",
                            title: "ListenBrainz",
                            subtitle: settings.listenBrainzEnabled
                                ? ReChordL10n.string("connected", fallback: "Connected")
                                : ReChordL10n.string("off", fallback: "Off"),
                            isOn: Binding(
                                get: { settings.listenBrainzEnabled },
                                set: { enabled in
                                    settings.listenBrainzEnabled = enabled
                                    if enabled {
                                        NotificationCenter.default.post(name: .rechordListenBrainzTokenDidChange, object: nil)
                                    }
                                }
                            ),
                            colors: colors
                        )

                        if settings.listenBrainzEnabled {
                            ReChordRowDivider(colors: colors)

                            ReChordSettingsToggleRow(
                                icon: "waveform",
                                title: ReChordL10n.string(
                                    "scrobble_primary_artist_only",
                                    fallback: "Only scrobble primary artist"
                                ),
                                subtitle: ReChordL10n.string(
                                    "scrobble_primary_artist_only_subtitle",
                                    fallback: "Use the first artist when a track credits multiple artists"
                                ),
                                isOn: Binding(
                                    get: { settings.scrobblePrimaryArtistOnly },
                                    set: { settings.scrobblePrimaryArtistOnly = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }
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
                            let sent = await ListenBrainzClient.shared.flushOutbox(ignoreBackoff: true)
                            pendingCount = await ListenBrainzClient.shared.pendingCount()
                            isErrorStatus = false
                            statusMessage = sent > 0
                                ? "Delivered \(sent) queued scrobble(s)."
                                : "All queued listens checked."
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

                if hasSavedToken {
                    ReChordSettingsGroup(colors: colors) {
                        Button {
                            showDisconnectConfirm = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 22, height: 22)
                                Text(ReChordL10n.string("disconnect", fallback: "Disconnect"))
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(isErrorStatus ? ReChordPalette.accentRed : colors.onSurfaceVariant)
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
            let saved = await ListenBrainzClient.shared.savedToken()
            tokenInput = saved
            hasSavedToken = !saved.isEmpty
            pendingCount = await ListenBrainzClient.shared.pendingCount()
            onTokenChanged?(hasSavedToken)
            if hasSavedToken {
                if case .valid(let user) = await ListenBrainzClient.shared.validateToken(saved), !user.isEmpty {
                    verifiedUsername = user
                }
            }
        }
        .confirmationDialog(
            ReChordL10n.string("disconnect", fallback: "Disconnect"),
            isPresented: $showDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("disconnect", fallback: "Disconnect"), role: .destructive) {
                Task {
                    await ListenBrainzClient.shared.setToken(nil)
                    settings?.listenBrainzEnabled = false
                    tokenInput = ""
                    hasSavedToken = false
                    verifiedUsername = nil
                    isErrorStatus = false
                    statusMessage = "Disconnected from ListenBrainz."
                    onTokenChanged?(false)
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
    }

    private func saveAndValidateToken() {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Task {
                await ListenBrainzClient.shared.setToken(nil)
                settings?.listenBrainzEnabled = false
                hasSavedToken = false
                verifiedUsername = nil
                isErrorStatus = false
                statusMessage = "Token removed."
                onTokenChanged?(false)
            }
            return
        }
        isValidating = true
        statusMessage = nil
        isErrorStatus = false
        Task {
            defer { isValidating = false }
            let validation = await ListenBrainzClient.shared.validateToken(trimmed)
            switch validation {
            case .valid(let username):
                await ListenBrainzClient.shared.setToken(trimmed)
                settings?.listenBrainzEnabled = true
                hasSavedToken = true
                verifiedUsername = username.isEmpty ? nil : username
                isErrorStatus = false
                statusMessage = username.isEmpty
                    ? "Token verified and saved to iOS Keychain."
                    : "Connected as @\(username)."
                onTokenChanged?(true)
                NotificationCenter.default.post(name: .rechordListenBrainzTokenDidChange, object: nil)
            case .invalid:
                isErrorStatus = true
                statusMessage = "ListenBrainz rejected that token. Check your user token at listenbrainz.org/settings/."
            case .networkError:
                // Allow offline save so the user can configure before reconnecting; outbox retries automatically.
                await ListenBrainzClient.shared.setToken(trimmed)
                settings?.listenBrainzEnabled = true
                hasSavedToken = true
                isErrorStatus = false
                statusMessage = "Token saved to iOS Keychain. Could not reach ListenBrainz to verify right now."
                onTokenChanged?(true)
                NotificationCenter.default.post(name: .rechordListenBrainzTokenDidChange, object: nil)
            }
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
