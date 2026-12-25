// ListenBrainz scrobbling settings & ReChord Backup/Restore (Files + iCloud Drive).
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
