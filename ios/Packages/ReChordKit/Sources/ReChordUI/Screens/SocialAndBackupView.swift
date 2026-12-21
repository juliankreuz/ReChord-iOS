// ReChordUI — Replay Listening Stats, Listen Together Party, ListenBrainz Scrobbling & Backup/Restore v1.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Replay / Year-in-Review Stats

public struct ReplayStatsView: View {
    public let stats: ListeningStatsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(stats: ListeningStatsStore) {
        self.stats = stats
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        let summary = stats.summary
        List {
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

// MARK: - Listen Together Party Screen

public struct ListenTogetherView: View {
    public let store: ListenTogetherStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var roomCode = ""
    @State private var displayName = ""

    public init(store: ListenTogetherStore, player: ReChordPlayerEngine) {
        self.store = store
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        Form {
            Section("Status") {
                LabeledContent("Connection", value: store.state.rawValue.capitalized)
                if store.clock.sampleCount > 0 {
                    LabeledContent("Clock RTT", value: "\(Int(store.clock.bestRttMs.rounded())) ms")
                }
                if !store.party.roomCode.isEmpty && store.state == .connected {
                    LabeledContent("Room Code", value: store.party.roomCode)
                }
                if let err = store.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(ReChordPalette.accentRed)
                }
            }
            .listRowBackground(colors.surfaceVariant)

            Section("Party Room") {
                TextField("Room Code (e.g. CHORD7)", text: $roomCode)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.characters)
                    #endif
                TextField("Display Name", text: $displayName)
                TextField("Party Server URL", text: Binding(
                    get: { store.serverURLString },
                    set: { store.serverURLString = $0 }
                ))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif

                if store.state == .connected {
                    Button("Sync Current Track to Party") {
                        store.sendPlaybackCommand(
                            type: player.isPlaying ? "play" : "pause",
                            positionMs: player.clock.currentTime * 1000.0,
                            song: player.currentSong
                        )
                    }
                    Button("Leave Party", role: .destructive) {
                        store.disconnect()
                    }
                } else {
                    Button("Join / Create Room") {
                        store.joinRoom(code: roomCode, displayName: displayName)
                    }
                    .disabled(roomCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .listRowBackground(colors.surfaceVariant)

            if !store.party.members.isEmpty && store.state == .connected {
                Section("Listeners (\(store.party.members.count))") {
                    ForEach(store.party.members, id: \.self) { member in
                        Label(member, systemImage: "person.wave.2")
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("Listen Together")
    }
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var exportDocument: ReChordBackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var statusMessage: String?

    public init(settings: AppSettings, stats: ListeningStatsStore) {
        self.settings = settings
        self.stats = stats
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
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let decoded = try ReChordBackupCodec.decode(data)
                let summary = ReChordBackupCodec.apply(decoded, to: settings, stats: stats)
                statusMessage = "Restored \(summary.settingsCount) settings & \(summary.months) Replay month(s) from \(summary.versionName)."
            } catch {
                statusMessage = "Import rejected: \(error.localizedDescription)"
            }
        }
    }
}
