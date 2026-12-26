// ReChordFeatureUI — Single Add-on Editor Sheet (Add / Edit / Quality / Share / Delete).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

struct AddonEditorSheet: View {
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
    @State private var copiedShareLink = false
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
                        header: ReChordL10n.string("addon_url_header", fallback: "Add-on URL or Share Code"),
                        footer: ReChordL10n.string(
                            "addon_url_footer",
                            fallback: "Enter a manifest URL, rechord-addon:// share link, share code, or JSON payload."
                        ),
                        topSpacing: 16,
                        colors: colors
                    ) {
                        TextField("https://addon.example.com or rechord-addon://…", text: $urlInput)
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

                    if let existing {
                        ReChordSettingsGroup(header: "Manage", colors: colors) {
                            Button {
                                let shareLink = AddonUrlCodec.encodeShareLink(existing.baseURL)
                                if !shareLink.isEmpty {
                                    copyTextToPasteboard(shareLink)
                                    copiedShareLink = true
                                }
                            } label: {
                                ReChordSettingsRow(
                                    icon: copiedShareLink ? "checkmark" : "link",
                                    title: copiedShareLink
                                        ? ReChordL10n.string("addon_share_link_copied", fallback: "Add-on share link copied")
                                        : ReChordL10n.string("copy_addon_share_link", fallback: "Copy share link"),
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)

                            ReChordRowDivider(startInset: 16, colors: colors)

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
