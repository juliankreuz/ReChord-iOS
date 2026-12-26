// ReChordFeatureUI — Native iOS HIG connection sheets for WebDAV, SMB, and Jellyfin (Android SourcesScreen parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers

// MARK: - WebDAV Account Connect Sheet

struct WebDAVConnectSheet: View {
    let store: RemoteLibraryStore
    let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var serverURL: String
    @State private var username: String
    @State private var password: String = ""
    @State private var didLoadCredentials = false
    @State private var isTesting = false
    @State private var testStatus: String?
    @State private var testSucceeded = false

    init(store: RemoteLibraryStore, onSaved: (() -> Void)? = nil) {
        self.store = store
        self.onSaved = onSaved
        let existing = store.primaryWebDAV
        _serverURL = State(initialValue: existing?.baseURL ?? "")
        _username = State(initialValue: existing?.username ?? "")
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var canSubmit: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isTesting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        ReChordL10n.string(
                            "webdav_server_url_hint",
                            fallback: "https://cloud.example.com/remote.php/dav/files/user/Music"
                        ),
                        text: $serverURL
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: serverURL) { _, _ in testStatus = nil }

                    TextField(
                        ReChordL10n.string("username", fallback: "Username"),
                        text: $username
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: username) { _, _ in testStatus = nil }

                    SecureField(
                        ReChordL10n.string("password", fallback: "Password"),
                        text: $password
                    )
                    .onChange(of: password) { _, _ in testStatus = nil }
                } header: {
                    Text(ReChordL10n.string("webdav", fallback: "WebDAV"))
                } footer: {
                    Text(ReChordL10n.string(
                        "webdav_description",
                        fallback: "Point ReChord at a WebDAV music folder — your Nextcloud Music directory or any server speaking WebDAV."
                    ))
                }

                Section {
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text(ReChordL10n.string("test_connection", fallback: "Test connection"))
                                .foregroundStyle(canSubmit ? colors.primary : colors.onSurfaceVariant)
                            Spacer()
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(!canSubmit)

                    if let status = testStatus {
                        Label(
                            status,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? colors.primary : ReChordPalette.accentRed)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("webdav", fallback: "WebDAV"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                guard !didLoadCredentials else { return }
                didLoadCredentials = true
                if let existing = store.primaryWebDAV {
                    password = store.password(for: existing)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("save", fallback: "Save")) {
                        store.savePrimaryWebDAV(
                            url: serverURL,
                            username: username,
                            password: password
                        )
                        onSaved?()
                        dismiss()
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private func runTest() {
        isTesting = true
        testStatus = nil
        let targetURL = serverURL
        let user = username
        let pass = password
        Task { @MainActor in
            let result = await WebDAVClient.shared.testConnection(
                urlString: targetURL,
                username: user,
                password: pass
            )
            isTesting = false
            switch result {
            case .success(let summary):
                testSucceeded = true
                testStatus = summary
            case .failure(let error):
                testSucceeded = false
                testStatus = error.localizedDescription
            }
        }
    }
}

// MARK: - SMB Account Connect Sheet (iOS HIG + Android 5-Field Parity)

struct SMBConnectSheet: View {
    let store: RemoteLibraryStore
    let onSaved: (() -> Void)?
    let onOpenFilesShare: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var host: String
    @State private var share: String
    @State private var folderPath: String
    @State private var username: String
    @State private var password: String = ""
    @State private var didLoadCredentials = false
    @State private var isTesting = false
    @State private var testStatus: String?
    @State private var testSucceeded = false

    init(
        store: RemoteLibraryStore,
        onSaved: (() -> Void)? = nil,
        onOpenFilesShare: (() -> Void)? = nil
    ) {
        self.store = store
        self.onSaved = onSaved
        self.onOpenFilesShare = onOpenFilesShare
        let existing = store.primarySMB
        _host = State(initialValue: existing?.baseURL ?? "")
        _share = State(initialValue: existing?.smbShare ?? "")
        _folderPath = State(initialValue: existing?.smbBasePath ?? "")
        _username = State(initialValue: existing?.username ?? "")
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var canSubmit: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isTesting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        ReChordL10n.string("smb_server_hint", fallback: "nas.local or 192.168.1.10:4445"),
                        text: $host
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: host) { _, _ in testStatus = nil }

                    TextField(
                        ReChordL10n.string("smb_share_hint", fallback: "Share name, e.g. Music"),
                        text: $share
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: share) { _, _ in testStatus = nil }

                    TextField(
                        ReChordL10n.string(
                            "smb_folder_hint",
                            fallback: "Folder inside the share, e.g. media/music (optional)"
                        ),
                        text: $folderPath
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: folderPath) { _, _ in testStatus = nil }

                    TextField(
                        ReChordL10n.string("username", fallback: "Username"),
                        text: $username
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()

                    SecureField(
                        ReChordL10n.string("password", fallback: "Password"),
                        text: $password
                    )
                } header: {
                    Text(ReChordL10n.string("smb", fallback: "SMB"))
                } footer: {
                    Text(ReChordL10n.string(
                        "smb_description",
                        fallback: "Point ReChord at a shared music folder — a NAS or Windows share speaking SMB."
                    ))
                }

                Section {
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text(ReChordL10n.string("test_connection", fallback: "Test connection"))
                                .foregroundStyle(canSubmit ? colors.primary : colors.onSurfaceVariant)
                            Spacer()
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(!canSubmit)

                    if let status = testStatus {
                        Label(
                            status,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? colors.primary : ReChordPalette.accentRed)
                    }
                }

                if let onOpenFilesShare {
                    Section {
                        Button {
                            onOpenFilesShare()
                            dismiss()
                        } label: {
                            Label(
                                ReChordL10n.string("smb_link_files_app", fallback: "Pick mounted share in Files"),
                                systemImage: "folder.badge.plus"
                            )
                            .foregroundStyle(colors.primary)
                        }
                    } footer: {
                        Text(ReChordL10n.string(
                            "smb_files_app_footer",
                            fallback: "Mount an SMB server once in Apple Files, then pick its folder here for native iOS SMBv3 streaming."
                        ))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("smb", fallback: "SMB"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                guard !didLoadCredentials else { return }
                didLoadCredentials = true
                if let existing = store.primarySMB {
                    password = store.password(for: existing)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("save", fallback: "Save")) {
                        store.savePrimarySMB(
                            host: host,
                            share: share,
                            basePath: folderPath,
                            username: username,
                            password: password
                        )
                        onSaved?()
                        dismiss()
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private func runTest() {
        isTesting = true
        testStatus = nil
        let targetHost = host
        let targetShare = share
        Task { @MainActor in
            let result = await SMBConnectionTester.testConnection(
                host: targetHost,
                share: targetShare
            )
            isTesting = false
            switch result {
            case .success(let summary):
                testSucceeded = true
                testStatus = summary
            case .failure(let error):
                testSucceeded = false
                testStatus = error.localizedDescription
            }
        }
    }
}

// MARK: - Jellyfin Account Connect Sheet (Android ServerEditorHost Parity)

struct JellyfinAccountConnectSheet: View {
    let store: JellyfinStore
    let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var serverURL: String
    @State private var username: String
    @State private var password: String = ""
    @State private var isTesting = false
    @State private var isSaving = false
    @State private var testStatus: String?
    @State private var testSucceeded = false

    init(store: JellyfinStore, onSaved: (() -> Void)? = nil) {
        self.store = store
        self.onSaved = onSaved
        _serverURL = State(initialValue: store.serverURL)
        _username = State(initialValue: store.username)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var canSubmit: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isTesting
            && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        ReChordL10n.string("jellyfin_server_url_hint", fallback: "https://jellyfin.example.com"),
                        text: $serverURL
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: serverURL) { _, _ in testStatus = nil }

                    TextField(
                        ReChordL10n.string("username", fallback: "Username"),
                        text: $username
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: username) { _, _ in testStatus = nil }

                    SecureField(
                        ReChordL10n.string("password", fallback: "Password"),
                        text: $password
                    )
                    .onChange(of: password) { _, _ in testStatus = nil }
                } header: {
                    Text(ReChordL10n.string("jellyfin", fallback: "Jellyfin"))
                } footer: {
                    Text(ReChordL10n.string(
                        "jellyfin_description",
                        fallback: "Connect ReChord to your Jellyfin server to browse and stream your original audio files directly."
                    ))
                }

                Section {
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text(ReChordL10n.string("test_connection", fallback: "Test connection"))
                                .foregroundStyle(
                                    !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isTesting && !isSaving
                                        ? colors.primary
                                        : colors.onSurfaceVariant
                                )
                            Spacer()
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting || isSaving)

                    if let status = testStatus {
                        Label(
                            status,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? colors.primary : ReChordPalette.accentRed)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("jellyfin", fallback: "Jellyfin"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        runSignInAndSave()
                    } label: {
                        if isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(ReChordL10n.string("save", fallback: "Save"))
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private func runTest() {
        isTesting = true
        testStatus = nil
        let url = serverURL
        Task { @MainActor in
            let result = await store.testConnection(serverURL: url)
            isTesting = false
            switch result {
            case .success(let serverName):
                testSucceeded = true
                if let name = serverName, !name.isEmpty {
                    testStatus = "Connected · \(name)"
                } else {
                    testStatus = ReChordL10n.string("connected", fallback: "Connected")
                }
            case .failure(let error):
                testSucceeded = false
                testStatus = error.localizedDescription
            }
        }
    }

    private func runSignInAndSave() {
        isSaving = true
        testStatus = nil
        let url = serverURL
        let user = username
        let pass = password
        Task { @MainActor in
            let result = await store.signInAndSave(serverURL: url, username: user, password: pass)
            isSaving = false
            switch result {
            case .success:
                onSaved?()
                dismiss()
            case .failure(let error):
                testSucceeded = false
                testStatus = error.localizedDescription
            }
        }
    }
}
