// ReChordUI — WebDAV / SMB Remote Libraries Browser & Atomic Local Audio Tag Editor Sheet.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

// MARK: - Remote Libraries (WebDAV & SMB)

public struct RemoteLibrariesView: View {
    public let store: RemoteLibraryStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showAddServer = false
    @State private var nameInput = ""
    @State private var urlInput = ""
    @State private var usernameInput = ""
    @State private var passwordInput = ""
    @State private var kindInput: RemoteServerProtocol = .webdav

    public init(store: RemoteLibraryStore, player: ReChordPlayerEngine) {
        self.store = store
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        List {
            Section {
                ForEach(store.servers) { server in
                    if server.kind == .webdav, let baseURL = URL(string: server.baseURL) {
                        NavigationLink {
                            WebDAVBrowserView(server: server, directoryURL: baseURL, store: store, player: player)
                        } label: {
                            serverRow(server)
                        }
                    } else {
                        serverRow(server)
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        store.removeServer(id: store.servers[idx].id)
                    }
                }

                if store.servers.isEmpty {
                    ContentUnavailableView(
                        "No Remote Libraries",
                        systemImage: "server.rack",
                        description: Text("Add a WebDAV server or connect an SMB NAS share via the iOS Files app.")
                    )
                }
            } header: {
                Text("Configured Servers")
            } footer: {
                Text("Tip: For SMBv3 NAS shares, connect in the Apple Files app (Connect to Server) and add the mounted folder in Local Hi-Res Library for native kernel-accelerated streaming.")
            }
            .listRowBackground(colors.surfaceVariant)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("WebDAV & SMB")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddServer = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddServer) {
            NavigationStack {
                Form {
                    Picker("Protocol", selection: $kindInput) {
                        ForEach(RemoteServerProtocol.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    TextField("Display Name", text: $nameInput)
                    TextField(kindInput == .webdav ? "https://nas.local/webdav/music" : "smb://nas.local/music", text: $urlInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("Username (optional)", text: $usernameInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Password (stored in Keychain)", text: $passwordInput)
                }
                .scrollContentBackground(.hidden)
                .background(colors.background.ignoresSafeArea())
                .navigationTitle("Add Remote Server")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showAddServer = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmedURL = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmedURL.isEmpty else { return }
                            let cfg = RemoteServerConfig(
                                name: nameInput.isEmpty ? trimmedURL : nameInput,
                                kind: kindInput,
                                baseURL: trimmedURL,
                                username: usernameInput
                            )
                            store.saveServer(cfg, password: passwordInput)
                            nameInput = ""
                            urlInput = ""
                            usernameInput = ""
                            passwordInput = ""
                            showAddServer = false
                        }
                        .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .tint(colors.primary)
        }
    }

    private func serverRow(_ server: RemoteServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: server.kind == .webdav ? "globe" : "externaldrive.connected.to.line.below")
                    .foregroundStyle(colors.onBackground)
                Text(server.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
            }
            Text(server.baseURL)
                .font(.caption)
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(1)
        }
    }
}

public struct WebDAVBrowserView: View {
    public let server: RemoteServerConfig
    public let directoryURL: URL
    public let store: RemoteLibraryStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var entries: [WebDAVEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(server: RemoteServerConfig, directoryURL: URL, store: RemoteLibraryStore, player: ReChordPlayerEngine) {
        self.server = server
        self.directoryURL = directoryURL
        self.store = store
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading directory…")
            } else if let errorMessage {
                ContentUnavailableView(
                    "Connection Error",
                    systemImage: "wifi.exclamationmark",
                    description: Text(errorMessage)
                )
            } else {
                List(entries) { entry in
                    Group {
                        if entry.isDirectory {
                            NavigationLink {
                                WebDAVBrowserView(server: server, directoryURL: entry.url, store: store, player: player)
                            } label: {
                                Label(entry.name, systemImage: "folder.fill")
                            }
                        } else if entry.isSupportedAudio {
                            Button {
                                playAudioEntry(entry)
                            } label: {
                                HStack {
                                    Image(systemName: "music.note")
                                        .foregroundStyle(colors.onBackground)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.body)
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        if let len = entry.contentLength {
                                            Text(ByteCountFormatter.string(fromByteCount: len, countStyle: .file))
                                                .font(.caption2)
                                                .foregroundStyle(colors.onSurfaceVariant)
                                        }
                                    }
                                    Spacer()
                                    Text(entry.url.pathExtension.uppercased())
                                        .font(.caption2.bold())
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowBackground(colors.surfaceVariant)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle(directoryURL.lastPathComponent.isEmpty ? server.name : directoryURL.lastPathComponent)
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            entries = try await WebDAVClient.shared.listDirectory(
                at: directoryURL,
                username: server.username,
                password: store.password(for: server)
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func playAudioEntry(_ entry: WebDAVEntry) {
        let song = WebDAVClient.song(from: entry, server: server)
        let headers = store.streamHeaders(for: server)
        let previousResolver = player.remoteStreamResolver
        player.remoteStreamResolver = { requested in
            if requested.sourceKind == .webdav,
               requested.videoId.hasPrefix("webdav:"),
               let rawURL = URL(string: String(requested.videoId.dropFirst("webdav:".count))) {
                let ext = rawURL.pathExtension.uppercased()
                let codec = ext.isEmpty ? "AAC" : ext
                return RemoteAudioSource(
                    url: rawURL,
                    headers: headers,
                    codecName: codec,
                    bitrateKbps: 0,
                    sourceKind: .webdav,
                    sourceName: server.name
                )
            }
            if let previousResolver {
                return try await previousResolver(requested)
            }
            throw WebDAVError.invalidURL
        }
        player.playCollection([song], startIndex: 0, shuffle: false)
    }
}

// MARK: - Atomic Local Audio Tag Editor Sheet

public struct TagEditorSheet: View {
    public let song: Song
    public let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var tags = AudioTagPayload()
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(song: Song, onSaved: @escaping () -> Void = {}) {
        self.song = song
        self.onSaved = onSaved
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            Form {
                if isLoading {
                    ProgressView("Reading embedded tags…")
                        .listRowBackground(colors.surfaceVariant)
                } else {
                    Section("Metadata") {
                        TextField("Title", text: $tags.title)
                        TextField("Artist", text: $tags.artist)
                        TextField("Album", text: $tags.album)
                        TextField("Year", text: $tags.year)
                        TextField("Track Number", text: $tags.trackNumber)
                    }
                    .listRowBackground(colors.surfaceVariant)

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(ReChordPalette.accentRed)
                        }
                        .listRowBackground(colors.surfaceVariant)
                    }

                    Section {
                        Text("Tags are written atomically to a temporary file and swapped cleanly so lossless FLAC and MP3 audio frames are never corrupted.")
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .listRowBackground(colors.surfaceVariant)
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Edit Audio Tags")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(isLoading || song.localURL == nil)
                }
            }
            .task {
                guard let url = song.localURL else {
                    isLoading = false
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let loaded = try? await AudioTagEditor.readTags(from: url) {
                    tags = loaded
                    if tags.title.isEmpty { tags.title = song.title }
                    if tags.artist.isEmpty { tags.artist = song.artist }
                }
                isLoading = false
            }
        }
        .tint(colors.primary)
    }

    private func save() {
        guard let url = song.localURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try AudioTagEditor.writeTags(tags, to: url)
            onSaved()
            dismiss()
        } catch {
            errorMessage = "Could not save tags: \(error.localizedDescription)"
        }
    }
}
