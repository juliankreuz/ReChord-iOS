// Settings — Download folder & file naming template editor.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Folder & File Naming Template Editor (Android DownloadPathTemplate.kt + SettingsChoicePages.kt parity)

struct DownloadTemplateEditorView: View {
    let title: String
    let isPlaylist: Bool
    @Binding var template: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String = ""

    private var defaultTemplate: String {
        isPlaylist ? DownloadPathTemplate.defaultPlaylistTemplate : DownloadPathTemplate.defaultTemplate
    }

    private var presets: [String] {
        isPlaylist ? DownloadPathTemplate.playlistPresets : DownloadPathTemplate.songPresets
    }

    private var availableTags: [String] {
        isPlaylist
            ? ["playlist", "tracknumber", "artist", "albumartist", "album", "title"]
            : ["artist", "albumartist", "album", "title", "tracknumber"]
    }

    private var validation: DownloadPathTemplate.ValidationResult {
        DownloadPathTemplate.validate(draft, isPlaylist: isPlaylist)
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let preview = DownloadPathTemplate.preview(template: draft, isPlaylist: isPlaylist)

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 1. Editable template field + validation banner
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_input_label", fallback: "Path template"),
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField(defaultTemplate, text: $draft)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(colors.onBackground)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled(true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(colors.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        validation.error != nil ? Color.red.opacity(0.75) : colors.outline.opacity(0.35),
                                        lineWidth: 1
                                    )
                            )

                        if let error = validation.error {
                            Label(validationErrorMessage(error), systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.red)
                        } else if let warning = validation.warning {
                            Label(validationWarningMessage(warning), systemImage: "info.circle")
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .padding(14)
                }

                // 2. Clickable placeholder tag chips
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_tags", fallback: "Insert tag"),
                    colors: colors
                ) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(availableTags, id: \.self) { tag in
                                Button {
                                    draft = DownloadPathTemplate.insertTag(tag, into: draft)
                                } label: {
                                    Text("{\(tag)}")
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                        .foregroundStyle(colors.onBackground)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(colors.background.opacity(0.8), in: Capsule())
                                        .overlay(Capsule().strokeBorder(colors.outline.opacity(0.35), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }

                // 3. Live preview (with album and single without album)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_preview_label", fallback: "Live preview"),
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ReChordL10n.string("download_preview_album", fallback: "Album track"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(preview.withAlbum)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(colors.onBackground)
                        }

                        ReChordRowDivider(startInset: 0, colors: colors)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(ReChordL10n.string("download_template_preview_no_album", fallback: "Without album"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(preview.withoutAlbum)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(colors.onBackground)
                        }
                    }
                    .padding(14)
                }

                // 4. Built-in presets
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_presets", fallback: "Presets"),
                    colors: colors
                ) {
                    ForEach(Array(presets.enumerated()), id: \.offset) { idx, preset in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            draft = preset
                        } label: {
                            HStack(spacing: 12) {
                                Text(preset)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(colors.onBackground)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                Spacer()
                                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == preset {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 5. Reset to default
                ReChordSettingsGroup(colors: colors) {
                    Button {
                        draft = defaultTemplate
                    } label: {
                        ReChordSettingsRow(
                            icon: "arrow.counterclockwise",
                            title: ReChordL10n.string("download_template_reset", fallback: "Reset"),
                            subtitle: defaultTemplate,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
        .onAppear {
            draft = template.isEmpty ? defaultTemplate : template
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ReChordL10n.string("download_template_save", fallback: "Save")) {
                    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    template = trimmed.isEmpty ? defaultTemplate : trimmed
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(!validation.isValid)
            }
        }
    }

    private func validationErrorMessage(_ error: DownloadPathTemplate.ValidationError) -> String {
        switch error {
        case .empty:
            return ReChordL10n.string("download_template_err_empty", fallback: error.defaultMessage)
        case .leadingSlash:
            return ReChordL10n.string("download_template_err_leading_slash", fallback: error.defaultMessage)
        case .trailingSlash:
            return ReChordL10n.string("download_template_err_trailing_slash", fallback: error.defaultMessage)
        case .emptySegment:
            return ReChordL10n.string("download_template_err_empty_segment", fallback: error.defaultMessage)
        case .parentTraversal:
            return ReChordL10n.string("download_template_err_parent_traversal", fallback: error.defaultMessage)
        case .driveOrSchemePrefix:
            return ReChordL10n.string("download_template_err_drive_prefix", fallback: error.defaultMessage)
        case .unclosedBrace:
            return ReChordL10n.string("download_template_err_unclosed_brace", fallback: error.defaultMessage)
        case .strayClosingBrace:
            return ReChordL10n.string("download_template_err_stray_brace", fallback: error.defaultMessage)
        case .nestedBrace:
            return ReChordL10n.string("download_template_err_nested_brace", fallback: error.defaultMessage)
        case .emptyTag:
            return ReChordL10n.string("download_template_err_empty_tag", fallback: error.defaultMessage)
        case let .unknownTag(found, suggestion):
            if let suggestion {
                let fmt = ReChordL10n.string("download_template_err_unknown_tag_suggest", fallback: "Unknown tag {%1$@}. Did you mean {%2$@}?")
                return String(format: fmt, found, suggestion)
            }
            let fmt = ReChordL10n.string("download_template_err_unknown_tag", fallback: "Unknown tag {%1$@}.")
            return String(format: fmt, found)
        case let .illegalCharacter(ch):
            let fmt = ReChordL10n.string("download_template_err_illegal_char", fallback: "Character '%1$@' is not allowed in file or folder names.")
            return String(format: fmt, String(ch))
        case .missingUniqueTag:
            return ReChordL10n.string("download_template_err_missing_unique", fallback: error.defaultMessage)
        }
    }

    private func validationWarningMessage(_ warning: DownloadPathTemplate.ValidationWarning) -> String {
        switch warning {
        case .playlistTagInSongTemplate:
            return ReChordL10n.string("download_template_warn_playlist", fallback: warning.defaultMessage)
        }
    }
}
