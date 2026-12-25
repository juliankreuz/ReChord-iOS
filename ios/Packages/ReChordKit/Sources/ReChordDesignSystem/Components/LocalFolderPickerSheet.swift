// ReChordUI — Shared "Select music folders" sheet (Android LocalFolderPickerDialog.kt parity).
// Used by both LocalMusicView ("Search specific folders" / "Manage folders") and Settings → Local Music.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordLibrary
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// Identifiable presentation token so `.sheet(item:)` guarantees atomic mode delivery
/// and fresh `@State` identity every time the folder picker opens.
public struct LocalFolderPickerRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let initialMode: LocalMusicScanMode?

    public init(id: UUID = UUID(), initialMode: LocalMusicScanMode? = nil) {
        self.id = id
        self.initialMode = initialMode
    }
}

/// Shared summary formatter matching Android `SettingsLocalMusicSection` `folderSummary`.
public enum LocalFolderSummary {
    @MainActor
    public static func describe(library: LocalLibraryStore) -> String {
        switch library.scanMode {
        case .notConfigured:
            return ReChordL10n.string(
                "local_not_scanned_yet",
                fallback: "Local Music hasn't been scanned yet. Open Local Music to scan your folders."
            )
        case .allFolders:
            return ReChordL10n.string("all_audio_folders", fallback: "All audio folders")
        case .specificFolders:
            switch library.bookmarkedFolders.count {
            case 0:
                return ReChordL10n.string("local_no_folders_selected", fallback: "No folders selected yet")
            case 1:
                return library.bookmarkedFolders[0].displayName
            default:
                return ReChordL10n.format(
                    "local_selected_folders_count",
                    fallback: "%1$lld folders",
                    Int64(library.bookmarkedFolders.count)
                )
            }
        }
    }

    @MainActor
    public static var builtInFolderDisplayName: String {
        #if os(iOS)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone"
        return "\(device) › ReChord"
        #else
        return "ReChord"
        #endif
    }
}

/// Modal folder-selection sheet matching Android `LocalFolderPickerDialog.kt`:
/// Specific folders / All folders chips, per-folder Include Subfolders switch,
/// optional Excluded folders drawer, system Files folder picker, and pinned confirm bar.
public struct LocalFolderPickerSheet: View {
    public let library: LocalLibraryStore
    public let minDurationSeconds: Int
    public let initialModeOverride: LocalMusicScanMode?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var mode: LocalMusicScanMode
    @State private var selectedFolders: [BookmarkedFolder]
    @State private var excludedFolders: [BookmarkedFolder]
    @State private var excludeExpanded: Bool
    @State private var showSystemPicker = false
    @State private var pickerTarget: PickerTarget = .selected
    @State private var discoveredSubdirectories: [URL] = []
    @State private var resolvedPathsByFolderId: [String: String] = [:]
    @State private var expiredFolderIds: Set<String> = []
    @State private var pickerErrorMessage: String?

    private enum PickerTarget {
        case selected
        case excluded
    }

    public init(
        library: LocalLibraryStore,
        minDurationSeconds: Int = 0,
        initialModeOverride: LocalMusicScanMode? = nil
    ) {
        self.library = library
        self.minDurationSeconds = minDurationSeconds
        self.initialModeOverride = initialModeOverride

        let resolvedInitialMode: LocalMusicScanMode = {
            if let override = initialModeOverride, override != .notConfigured {
                return override
            }
            if library.scanMode == .allFolders {
                return .allFolders
            }
            return .specificFolders
        }()
        _mode = State(initialValue: resolvedInitialMode)
        _selectedFolders = State(initialValue: library.bookmarkedFolders)
        _excludedFolders = State(initialValue: library.excludedFolders)
        _excludeExpanded = State(initialValue: !library.excludedFolders.isEmpty)
        _expiredFolderIds = State(initialValue: library.expiredFolderIds)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isAllMode: Bool {
        mode == .allFolders
    }

    private var canConfirm: Bool {
        isAllMode || !selectedFolders.isEmpty
    }

    private var builtInIncludedInSelection: Bool {
        selectedFolders.contains { $0.isBuiltInDocuments || $0.id == BookmarkedFolder.builtInDocumentsID }
    }

    private var expiredExtraSelectedFolders: [BookmarkedFolder] {
        selectedFolders.filter {
            !$0.isBuiltInDocuments
                && $0.id != BookmarkedFolder.builtInDocumentsID
                && expiredFolderIds.contains($0.id)
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 2-chip mode switcher matching Android ModeChip row
                HStack(spacing: 8) {
                    modeChip(
                        label: ReChordL10n.string("local_switch_to_specific_folders", fallback: "Specific folders"),
                        selected: !isAllMode
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            mode = .specificFolders
                        }
                    }

                    modeChip(
                        label: ReChordL10n.string("local_switch_to_all_folders", fallback: "All folders"),
                        selected: isAllMode
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            mode = .allFolders
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if isAllMode {
                            allFoldersBody
                        } else {
                            specificFoldersBody
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }

                Divider()
                    .overlay(colors.outline.opacity(0.6))

                // Pinned bottom action bar matching Android LocalFolderPickerDialog
                HStack(spacing: 10) {
                    Spacer()

                    Button {
                        dismiss()
                    } label: {
                        Text(ReChordL10n.string("cancel", fallback: "Cancel"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        library.applyFolderSelection(
                            mode: mode,
                            folders: selectedFolders,
                            excluded: excludedFolders,
                            minDurationSeconds: minDurationSeconds
                        )
                        dismiss()
                    } label: {
                        Text(confirmButtonLabel)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(canConfirm ? colors.onPrimary : colors.onSurfaceVariant.opacity(0.6))
                            .lineLimit(1)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 44)
                            .background(
                                Capsule().fill(canConfirm ? colors.primary : colors.onBackground.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canConfirm)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(colors.background)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("local_folder_picker_title", fallback: "Select music folders"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task {
                await loadFolderMetadataAsync()
            }
            .fileImporter(
                isPresented: $showSystemPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let folderURL = urls.first {
                        handlePickedFolder(folderURL)
                    }
                case .failure(let error):
                    pickerErrorMessage = error.localizedDescription
                }
            }
            .alert(
                ReChordL10n.string("error", fallback: "Error"),
                isPresented: Binding(
                    get: { pickerErrorMessage != nil },
                    set: { if !$0 { pickerErrorMessage = nil } }
                )
            ) {
                Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {
                    pickerErrorMessage = nil
                }
            } message: {
                if let pickerErrorMessage {
                    Text(pickerErrorMessage)
                }
            }
            .rechordInteractiveBackNavigation()
        }
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
    }

    private var confirmButtonLabel: String {
        if isAllMode {
            return ReChordL10n.string("local_search_all_folders", fallback: "Search all folders")
        }
        return ReChordL10n.format(
            "local_start_scan_folders",
            fallback: "Scan %1$lld folders",
            Int64(selectedFolders.count)
        )
    }

    // MARK: - Mode Chip (Android ModeChip Parity)

    private func modeChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(label)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.horizontal, 12)
            .background(
                Capsule().fill(selected ? colors.primary : colors.onBackground.opacity(0.07))
            )
            .overlay(
                Capsule().stroke(selected ? colors.primary : colors.outline, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Specific Folders Body

    @ViewBuilder
    private var specificFoldersBody: some View {
        foldersListSection(
            isExcludedList: false,
            folders: $selectedFolders
        )

        Divider()
            .overlay(colors.outline.opacity(0.6))
            .padding(.vertical, 2)

        systemPickerButton(target: .selected)

        // Built-in ReChord Documents folder quick toggle + any subfolders inside it
        quickLocalFoldersPane(isExcludedList: false)
    }

    // MARK: - All Folders Body

    @ViewBuilder
    private var allFoldersBody: some View {
        Text(ReChordL10n.string("local_all_folders_hint", fallback: "Scanning all music on this device."))
            .font(.system(size: 14))
            .foregroundStyle(colors.onSurfaceVariant)
            .padding(.vertical, 2)

        // Surface any expired external linked folders so the user can remove or re-pick them
        // even while staying in All Folders mode.
        if !expiredExtraSelectedFolders.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(ReChordL10n.string("local_music_folder", fallback: "Local music folder"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ReChordPalette.accentRed)

                ForEach(expiredExtraSelectedFolders) { folder in
                    folderCardRow(
                        folder: folder,
                        onToggleSubfolders: { include in
                            if let idx = selectedFolders.firstIndex(where: { $0.id == folder.id }) {
                                selectedFolders[idx].includeSubfolders = include
                            }
                        },
                        onRemove: {
                            selectedFolders.removeAll { $0.id == folder.id }
                            resolvedPathsByFolderId.removeValue(forKey: folder.id)
                            expiredFolderIds.remove(folder.id)
                        }
                    )
                }
            }
        }

        // Collapsible "Exclude folders (optional)" header matching Android ExcludeFoldersHeader
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                excludeExpanded.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                Text(excludeHeaderTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: excludeExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.onBackground.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline.opacity(0.55), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)

        if excludeExpanded {
            foldersListSection(
                isExcludedList: true,
                folders: $excludedFolders
            )

            Divider()
                .overlay(colors.outline.opacity(0.6))
                .padding(.vertical, 2)

            systemPickerButton(target: .excluded)

            if !discoveredSubdirectories.isEmpty {
                quickLocalFoldersPane(isExcludedList: true)
            }
        }
    }

    private var excludeHeaderTitle: String {
        let base = ReChordL10n.string("local_exclude_folders_optional", fallback: "Exclude folders (optional)")
        return excludedFolders.isEmpty ? base : "\(base) (\(excludedFolders.count))"
    }

    // MARK: - Selected / Excluded Folders List (Android SelectedFoldersPane Parity)

    @ViewBuilder
    private func foldersListSection(
        isExcludedList: Bool,
        folders: Binding<[BookmarkedFolder]>
    ) -> some View {
        let baseTitle = isExcludedList
            ? ReChordL10n.string("local_excluded_folders", fallback: "Excluded folders")
            : ReChordL10n.string("local_music_folder", fallback: "Local music folder")
        let headerText = folders.wrappedValue.isEmpty
            ? baseTitle
            : "\(baseTitle) (\(folders.wrappedValue.count))"

        VStack(alignment: .leading, spacing: 6) {
            Text(headerText)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant)

            if folders.wrappedValue.isEmpty {
                Text(ReChordL10n.string("local_no_folders_selected", fallback: "No folders selected yet"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.onBackground.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(colors.outline.opacity(0.55), lineWidth: 1)
                    )
            } else {
                VStack(spacing: 6) {
                    ForEach(folders.wrappedValue) { folder in
                        folderCardRow(
                            folder: folder,
                            onToggleSubfolders: { include in
                                if let idx = folders.wrappedValue.firstIndex(where: { $0.id == folder.id }) {
                                    folders.wrappedValue[idx].includeSubfolders = include
                                }
                            },
                            onRemove: {
                                folders.wrappedValue.removeAll { $0.id == folder.id }
                                resolvedPathsByFolderId.removeValue(forKey: folder.id)
                                expiredFolderIds.remove(folder.id)
                            }
                        )
                    }
                }
            }
        }
    }

    private func folderCardRow(
        folder: BookmarkedFolder,
        onToggleSubfolders: @escaping (Bool) -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        let expired = expiredFolderIds.contains(folder.id)
        let includeLabel = ReChordL10n.string("local_include_subfolders", fallback: "Include subfolders")
        return HStack(spacing: 10) {
            Image(systemName: expired ? "exclamationmark.triangle" : "folder")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(expired ? ReChordPalette.accentRed : colors.onBackground)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.displayName)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)

                if expired {
                    Text(ReChordL10n.string(
                        "local_folder_permission_expired",
                        fallback: "Folder access expired — re-select folder"
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(ReChordPalette.accentRed)
                    .lineLimit(1)
                } else {
                    Text(includeLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Toggle(includeLabel, isOn: Binding(
                get: { folder.includeSubfolders },
                set: { onToggleSubfolders($0) }
            ))
            .labelsHidden()
            .tint(colors.isDark ? Color(white: 0.45) : .black)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("remove", fallback: "Remove"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colors.onBackground.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(colors.outline.opacity(0.55), lineWidth: 1)
        )
    }

    // MARK: - System Folder Picker Button (Android FolderBrowserPane SAF Button Parity)

    private func systemPickerButton(target: PickerTarget) -> some View {
        Button {
            pickerTarget = target
            showSystemPicker = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 16, weight: .medium))
                Text(ReChordL10n.string(
                    "local_add_folder_system_picker",
                    fallback: "Add folder via system picker"
                ))
                .font(.system(size: 14.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(colors.onBackground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .background(
                Capsule().fill(colors.onBackground.opacity(0.06))
            )
            .overlay(
                Capsule().stroke(colors.outline, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Built-in App Folder & Subdirectories Browser

    @ViewBuilder
    private func quickLocalFoldersPane(isExcludedList: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !isExcludedList {
                quickToggleRow(
                    title: LocalFolderSummary.builtInFolderDisplayName,
                    isChecked: builtInIncludedInSelection,
                    icon: builtInIncludedInSelection ? "folder.fill" : "folder"
                ) {
                    toggleBuiltInDocumentsFolder()
                }
            }

            ForEach(discoveredSubdirectories, id: \.standardizedFileURL.path) { dirURL in
                let checked = isDirectoryChecked(dirURL, inExcludedList: isExcludedList)
                quickToggleRow(
                    title: dirURL.lastPathComponent,
                    isChecked: checked,
                    icon: checked ? "folder.fill" : "folder"
                ) {
                    toggleDirectory(dirURL, inExcludedList: isExcludedList)
                }
            }
        }
    }

    private func quickToggleRow(
        title: String,
        isChecked: Bool,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isChecked ? colors.primary : colors.onSurfaceVariant)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isChecked ? colors.onBackground : colors.onSurfaceVariant)
                Text(title)
                    .font(.system(size: 14.5, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Spacer()
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Async Metadata Loader (Off Main Thread)

    private func loadFolderMetadataAsync() async {
        let initialSelected = selectedFolders
        let initialExcluded = excludedFolders
        let docsURL = LocalLibraryStore.builtInDocumentsURL

        let result = await Task.detached(priority: .userInitiated) { () -> ([URL], [String: String], Set<String>) in
            var subdirs: [URL] = []
            if let docs = docsURL {
                let items = (try? FileManager.default.contentsOfDirectory(
                    at: docs,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )) ?? []
                subdirs = items
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            }

            var resolved: [String: String] = [:]
            var expired: Set<String> = []
            for folder in initialSelected + initialExcluded {
                if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
                    if let docsURL {
                        resolved[folder.id] = LocalLibraryScanner.canonicalPath(for: docsURL)
                    }
                    continue
                }
                if let url = LocalLibraryStore.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL) {
                    resolved[folder.id] = LocalLibraryScanner.canonicalPath(for: url)
                } else {
                    expired.insert(folder.id)
                }
            }
            return (subdirs, resolved, expired)
        }.value

        let activeIds = Set((selectedFolders + excludedFolders).map(\.id))
        discoveredSubdirectories = result.0
        for (id, path) in result.1 where activeIds.contains(id) && resolvedPathsByFolderId[id] == nil {
            resolvedPathsByFolderId[id] = path
        }
        expiredFolderIds.formUnion(result.2.intersection(activeIds))
    }

    // MARK: - Folder Mutations

    private func toggleBuiltInDocumentsFolder() {
        if builtInIncludedInSelection {
            selectedFolders.removeAll { $0.isBuiltInDocuments || $0.id == BookmarkedFolder.builtInDocumentsID }
            resolvedPathsByFolderId.removeValue(forKey: BookmarkedFolder.builtInDocumentsID)
        } else {
            let folder = BookmarkedFolder.builtInDocuments(displayName: LocalFolderSummary.builtInFolderDisplayName)
            selectedFolders.append(folder)
            if let docsURL = LocalLibraryStore.builtInDocumentsURL {
                resolvedPathsByFolderId[folder.id] = LocalLibraryScanner.canonicalPath(for: docsURL)
            }
        }
    }

    private func isDirectoryChecked(_ url: URL, inExcludedList: Bool) -> Bool {
        let targetPath = LocalLibraryScanner.canonicalPath(for: url)
        let list = inExcludedList ? excludedFolders : selectedFolders
        return list.contains { folder in
            resolvedPathsByFolderId[folder.id] == targetPath
        }
    }

    private func toggleDirectory(_ url: URL, inExcludedList: Bool) {
        let targetPath = LocalLibraryScanner.canonicalPath(for: url)
        if inExcludedList {
            if let existing = excludedFolders.first(where: { resolvedPathsByFolderId[$0.id] == targetPath }) {
                excludedFolders.removeAll { $0.id == existing.id }
                resolvedPathsByFolderId.removeValue(forKey: existing.id)
                expiredFolderIds.remove(existing.id)
            } else if let created = BookmarkedFolder.from(url: url, includeSubfolders: true) {
                excludedFolders.append(created)
                resolvedPathsByFolderId[created.id] = targetPath
            }
        } else {
            if let existing = selectedFolders.first(where: { resolvedPathsByFolderId[$0.id] == targetPath }) {
                selectedFolders.removeAll { $0.id == existing.id }
                resolvedPathsByFolderId.removeValue(forKey: existing.id)
                expiredFolderIds.remove(existing.id)
            } else if let created = BookmarkedFolder.from(url: url, includeSubfolders: true) {
                selectedFolders.append(created)
                resolvedPathsByFolderId[created.id] = targetPath
            }
        }
    }

    private func handlePickedFolder(_ url: URL) {
        let targetPath = LocalLibraryScanner.canonicalPath(for: url)
        if let docsURL = LocalLibraryStore.builtInDocumentsURL,
           targetPath == LocalLibraryScanner.canonicalPath(for: docsURL),
           pickerTarget == .selected {
            if !builtInIncludedInSelection {
                let folder = BookmarkedFolder.builtInDocuments(displayName: LocalFolderSummary.builtInFolderDisplayName)
                selectedFolders.append(folder)
                resolvedPathsByFolderId[folder.id] = targetPath
            }
            return
        }

        guard let created = BookmarkedFolder.from(url: url, includeSubfolders: true) else { return }
        switch pickerTarget {
        case .selected:
            if let expiredIdx = selectedFolders.firstIndex(where: {
                expiredFolderIds.contains($0.id) && $0.displayName == created.displayName
            }) {
                let old = selectedFolders[expiredIdx]
                var refreshed = created
                refreshed.includeSubfolders = old.includeSubfolders
                selectedFolders[expiredIdx] = refreshed
                expiredFolderIds.remove(old.id)
                resolvedPathsByFolderId.removeValue(forKey: old.id)
                resolvedPathsByFolderId[refreshed.id] = targetPath
                return
            }
            let duplicate = selectedFolders.contains { folder in
                resolvedPathsByFolderId[folder.id] == targetPath
                    || (folder.displayName == created.displayName && folder.bookmarkData == created.bookmarkData)
            }
            if !duplicate {
                selectedFolders.append(created)
                resolvedPathsByFolderId[created.id] = targetPath
            }
        case .excluded:
            if let expiredIdx = excludedFolders.firstIndex(where: {
                expiredFolderIds.contains($0.id) && $0.displayName == created.displayName
            }) {
                let old = excludedFolders[expiredIdx]
                var refreshed = created
                refreshed.includeSubfolders = old.includeSubfolders
                excludedFolders[expiredIdx] = refreshed
                expiredFolderIds.remove(old.id)
                resolvedPathsByFolderId.removeValue(forKey: old.id)
                resolvedPathsByFolderId[refreshed.id] = targetPath
                return
            }
            let duplicate = excludedFolders.contains { folder in
                resolvedPathsByFolderId[folder.id] == targetPath
                    || (folder.displayName == created.displayName && folder.bookmarkData == created.bookmarkData)
            }
            if !duplicate {
                excludedFolders.append(created)
                resolvedPathsByFolderId[created.id] = targetPath
            }
        }
    }
}
