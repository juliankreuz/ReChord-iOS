// Monochrome Settings UI primitives (Android SettingsPrimitives.kt parity).
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

// MARK: - Android SettingsPrimitives.kt SwiftUI Parity Components

public struct ReChordSettingsGroup<Content: View>: View {
    public let header: String?
    public let footer: String?
    public let topSpacing: CGFloat
    public let colors: ReChordColors
    private let content: () -> Content

    public init(
        header: String? = nil,
        footer: String? = nil,
        topSpacing: CGFloat = 26,
        colors: ReChordColors,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.header = header
        self.footer = footer
        self.topSpacing = topSpacing
        self.colors = colors
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                Text(header.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.35)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.leading, 20)
                    .padding(.trailing, 16)
                    .padding(.top, topSpacing)
                    .padding(.bottom, 8)
            } else {
                Spacer().frame(height: topSpacing)
            }

            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity)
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
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)

            if let footer {
                Text(footer)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
        }
    }
}

public struct ReChordRowDivider: View {
    public let startInset: CGFloat
    public let colors: ReChordColors

    public init(startInset: CGFloat = 52, colors: ReChordColors) {
        self.startInset = startInset
        self.colors = colors
    }

    public var body: some View {
        Rectangle()
            .fill(colors.outline)
            .frame(height: 0.5)
            .padding(.leading, startInset)
    }
}

public struct ReChordSettingsRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    public let value: String?
    public let badge: String?
    public let showChevron: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        badge: String? = nil,
        showChevron: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.badge = badge
        self.showChevron = showChevron
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 14) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)

                        if let badge {
                            Text(badge.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colors.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(colors.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .layoutPriority(1)

            if value != nil || showChevron {
                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if let value {
                        Text(value)
                            .font(.system(size: 15))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    if showChevron {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// Nested toggle row hanging directly beneath a parent setting with no divider and tighter top spacing
/// (matches Android `SettingsPrimitives.kt` `SettingsSubRow`).
public struct ReChordSettingsSubRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    public let badge: String?
    @Binding public var isOn: Bool
    public let disabled: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self._isOn = isOn
        self.disabled = disabled
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(2)

                        if let badge {
                            Text(badge.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colors.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(colors.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(5)
                    }
                }

                Spacer(minLength: 10)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !disabled else { return }
                isOn.toggle()
            }

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .disabled(disabled)
        }
        .padding(.leading, icon != nil ? 16 : 52)
        .padding(.trailing, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(minHeight: 48)
        .opacity(disabled ? 0.45 : 1.0)
    }
}

public struct ReChordSettingsToggleRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    @Binding public var isOn: Bool
    public let disabled: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.disabled = disabled
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 14) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .frame(width: 22, height: 22, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 10)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .disabled(disabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .opacity(disabled ? 0.45 : 1.0)
    }
}

public struct ReChordSettingsSearchField: View {
    @Binding public var query: String
    public let colors: ReChordColors

    public init(query: Binding<String>, colors: ReChordColors) {
        self._query = query
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
            TextField(ReChordL10n.string("settings_search_hint", fallback: "Search settings"), text: $query)
                .font(.system(size: 15))
                .foregroundStyle(colors.onBackground)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReChordL10n.string("clear_search", fallback: "Clear search"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
        .rechordKeepKeyboardOnTap()
    }
}
