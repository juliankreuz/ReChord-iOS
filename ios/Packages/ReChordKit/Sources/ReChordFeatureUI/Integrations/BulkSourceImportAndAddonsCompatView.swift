// Bulk Source Import sheet & standalone Add-ons compatibility wrapper.
import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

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
                    Text(ReChordL10n.string(
                        "addon_bulk_import_hint",
                        fallback: "Paste one add-on URL, share link, or share code per line. Blank lines and # comments are ignored. Sources are validated in order and duplicates are skipped automatically."
                    ))
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            if rawURLsText.isEmpty {
                                Text(verbatim: "https://addon-one.example.com\nrechord-addon://eyJ1cmwiOi...")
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
