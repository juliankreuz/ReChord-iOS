// ReChordUI — Supporting sheets for local track actions:
// WebDAVUploadSheet (streaming HTTP PUT upload) and LocalFolderTracksSheet (Open folder viewer).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

// MARK: - WebDAV Upload Sheet

/// Streams a standalone local audio file to a configured WebDAV server via RFC 4918 HTTP `PUT`.
public struct WebDAVUploadSheet: View {
    public let song: Song
    public let library: LocalLibraryStore?
    public let remoteLibraries: RemoteLibraryStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var uploadingServerId: String?
    @State private var uploadedServerName: String?
    @State private var errorMessage: String?

    public init(
        song: Song,
        library: LocalLibraryStore? = nil,
        remoteLibraries: RemoteLibraryStore
    ) {
        self.song = song
        self.library = library
        self.remoteLibraries = remoteLibraries
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var webdavServers: [RemoteServerConfig] {
        remoteLibraries.servers.filter { $0.kind == .webdav && $0.enabled }
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SongArtworkView(song: song, size: 48, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            Text(song.localURL?.lastPathComponent ?? song.artist)
                                .font(.caption)
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .listRowBackground(colors.surfaceVariant)
                }

                if let uploadedServerName {
                    Section {
                        Label(
                            String(
                                format: ReChordL10n.string("webdav_upload_success", fallback: "Uploaded to %@"),
                                uploadedServerName
                            ),
                            systemImage: "checkmark.circle.fill"
                        )
                        .foregroundStyle(ReChordPalette.verifiedGreen)
                        .listRowBackground(colors.surfaceVariant)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(ReChordPalette.accentRed)
                            .listRowBackground(colors.surfaceVariant)
                    }
                }

                Section(ReChordL10n.string("upload_to_webdav", fallback: "Upload to WebDAV")) {
                    if webdavServers.isEmpty {
                        Text(ReChordL10n.string("webdav_no_servers", fallback: "No enabled WebDAV servers configured."))
                            .font(.subheadline)
                            .foregroundStyle(colors.onSurfaceVariant)
                            .listRowBackground(colors.surfaceVariant)
                    } else {
                        ForEach(webdavServers) { server in
                            Button {
                                upload(to: server)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "externaldrive.connected.to.line.below")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(server.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        Text(server.baseURL)
                                            .font(.caption)
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if uploadingServerId == server.id {
                                        ProgressView()
                                            .tint(colors.primary)
                                    } else {
                                        Image(systemName: "icloud.and.arrow.up")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(uploadingServerId != nil || song.isCueSplitTrack || song.localURL == nil)
                            .listRowBackground(colors.surfaceVariant)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("upload_to_webdav", fallback: "Upload to WebDAV"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func upload(to server: RemoteServerConfig) {
        guard uploadingServerId == nil else { return }
        guard !song.isCueSplitTrack, let localURL = song.localURL else {
            errorMessage = AudioTagEditorError.cueSplitTrackUnsupported.localizedDescription
            return
        }
        guard let destDir = URL(string: server.baseURL) else {
            errorMessage = "Invalid WebDAV server URL."
            return
        }
        uploadingServerId = server.id
        uploadedServerName = nil
        errorMessage = nil

        let password = remoteLibraries.password(for: server)
        let lib = library
        Task { @MainActor in
            do {
                if let lib {
                    try await lib.withFolderAccess(for: localURL) {
                        _ = try await WebDAVClient.shared.uploadFile(
                            localURL: localURL,
                            to: destDir,
                            fileName: localURL.lastPathComponent,
                            username: server.username,
                            password: password
                        )
                    }
                } else {
                    let scoped = localURL.startAccessingSecurityScopedResource()
                    defer { if scoped { localURL.stopAccessingSecurityScopedResource() } }
                    _ = try await WebDAVClient.shared.uploadFile(
                        localURL: localURL,
                        to: destDir,
                        fileName: localURL.lastPathComponent,
                        username: server.username,
                        password: password
                    )
                }
                uploadingServerId = nil
                uploadedServerName = server.name
            } catch {
                uploadingServerId = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Local Folder Tracks Sheet (Now Playing / Quick Open Folder)

/// Displays all indexed local tracks residing in the same parent folder as `folderURL`.
public struct LocalFolderTracksSheet: View {
    public let folderURL: URL
    public let library: LocalLibraryStore
    public let player: ReChordPlayerEngine

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(folderURL: URL, library: LocalLibraryStore, player: ReChordPlayerEngine) {
        self.folderURL = folderURL
        self.library = library
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var folderPath: String {
        folderURL.standardizedFileURL.path
    }

    private var siblingSongs: [Song] {
        if let dirGroup = library.snapshot.directories.first(where: {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == folderPath
        }) {
            return dirGroup.songs
        }
        return library.snapshot.songs.filter { song in
            song.localURL?.deletingLastPathComponent().standardizedFileURL.path == folderPath
        }
    }

    public var body: some View {
        NavigationStack {
            let tracks = siblingSongs
            Group {
                if tracks.isEmpty {
                    ContentUnavailableView(
                        folderURL.lastPathComponent,
                        systemImage: "folder",
                        description: Text(folderPath)
                    )
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                Button {
                                    player.playCollection(tracks, startIndex: 0, shuffle: false)
                                    dismiss()
                                } label: {
                                    Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: true))

                                Button {
                                    player.playCollection(tracks, startIndex: 0, shuffle: true)
                                    dismiss()
                                } label: {
                                    Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: false))
                            }
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }

                        Section {
                            ForEach(Array(tracks.enumerated()), id: \.offset) { idx, song in
                                Button {
                                    player.playCollection(tracks, startIndex: idx, shuffle: false)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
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
                                        Spacer(minLength: 4)
                                        Text(song.formattedDuration)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(colors.surfaceVariant)
                            }
                        } header: {
                            Text(folderPath)
                                .font(.caption2)
                                .foregroundStyle(colors.onSurfaceVariant)
                                .textCase(nil)
                                .lineLimit(2)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(folderURL.lastPathComponent)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
