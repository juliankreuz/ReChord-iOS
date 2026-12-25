// ReChordUI — ReChord Android monochrome + Apple Music layout grammar (Theme.kt parity).
// Strict Light / Dark / AMOLED Black tokens with zero invented purple/violet accents.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI

/// ReChord authentic color constants matching `app/.../ui/theme/Theme.kt`.
public enum ReChordPalette {
    /// Monochrome primary accent (pure white on Dark/AMOLED, pure black on Light).
    public static let accent = Color.primary
    /// Apple Music / ReChord signature red (`0xFFFA2D48`), reserved for Replay rank badges,
    /// active favorite hearts, and destructive actions.
    public static let accentRed = Color(red: 250.0 / 255.0, green: 45.0 / 255.0, blue: 72.0 / 255.0)
    /// Neutral warm gold reserved strictly for Hi-Res / Gold Record indicators.
    public static let hiResGold = Color(red: 0.90, green: 0.74, blue: 0.34)
    /// Subtle status green reserved strictly for bit-perfect / optical sensor verification.
    public static let verifiedGreen = Color(red: 0.32, green: 0.84, blue: 0.52)
    /// Subtle amber for path adjustments / warnings.
    public static let warningAmber = Color(red: 0.92, green: 0.66, blue: 0.24)
}

/// Resolved Light / Dark / AMOLED Black surface palette matching Android `Theme.kt`.
public struct ReChordColors: Sendable {
    public let primary: Color
    public let onPrimary: Color
    public let background: Color
    public let onBackground: Color
    public let surface: Color
    public let surfaceVariant: Color
    public let onSurfaceVariant: Color
    public let surfaceContainerHigh: Color
    public let outline: Color
    public let isAmoled: Bool
    public let isDark: Bool

    public static func resolve(colorScheme: ColorScheme, preference: AppThemePreference) -> ReChordColors {
        let isAmoled = preference == .amoled
        let isDark = isAmoled || preference == .dark || (preference == .system && colorScheme == .dark)

        if isAmoled {
            return ReChordColors(
                primary: .white,
                onPrimary: .black,
                background: .black,
                onBackground: .white,
                surface: .black,
                surfaceVariant: .black,
                onSurfaceVariant: Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0),
                surfaceContainerHigh: .black,
                outline: Color(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x2E / 255.0),
                isAmoled: true,
                isDark: true
            )
        }
        if isDark {
            return ReChordColors(
                primary: .white,
                onPrimary: .black,
                background: .black,
                onBackground: .white,
                surface: Color(red: 0x0D / 255.0, green: 0x0D / 255.0, blue: 0x0F / 255.0),
                surfaceVariant: Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0),
                onSurfaceVariant: Color(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0),
                surfaceContainerHigh: Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0),
                outline: Color(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x2E / 255.0),
                isAmoled: false,
                isDark: true
            )
        }
        return ReChordColors(
            primary: .black,
            onPrimary: .white,
            background: .white,
            onBackground: .black,
            surface: Color(red: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF9 / 255.0),
            surfaceVariant: Color(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0),
            onSurfaceVariant: Color(red: 0x6E / 255.0, green: 0x6E / 255.0, blue: 0x73 / 255.0),
            surfaceContainerHigh: Color(red: 0xEC / 255.0, green: 0xEC / 255.0, blue: 0xF0 / 255.0),
            outline: Color(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xEA / 255.0),
            isAmoled: false,
            isDark: false
        )
    }
}

private struct ReChordThemePreferenceKey: EnvironmentKey {
    static let defaultValue: AppThemePreference = .system
}

private struct ReChordReduceDynamicBlurKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct ReChordSquareVideoThumbnailsKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct ReChordArtworkReloadNonceKey: EnvironmentKey {
    static let defaultValue: UInt64 = 0
}

private struct ReChordHideSystemTabBarKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct ReChordSystemColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

public extension EnvironmentValues {
    var rechordThemePreference: AppThemePreference {
        get { self[ReChordThemePreferenceKey.self] }
        set { self[ReChordThemePreferenceKey.self] = newValue }
    }

    var rechordReduceDynamicBlur: Bool {
        get { self[ReChordReduceDynamicBlurKey.self] }
        set { self[ReChordReduceDynamicBlurKey.self] = newValue }
    }

    var rechordSquareVideoThumbnails: Bool {
        get { self[ReChordSquareVideoThumbnailsKey.self] }
        set { self[ReChordSquareVideoThumbnailsKey.self] = newValue }
    }

    var rechordArtworkReloadNonce: UInt64 {
        get { self[ReChordArtworkReloadNonceKey.self] }
        set { self[ReChordArtworkReloadNonceKey.self] = newValue }
    }

    var rechordHideSystemTabBar: Bool {
        get { self[ReChordHideSystemTabBarKey.self] }
        set { self[ReChordHideSystemTabBarKey.self] = newValue }
    }

    /// Captures the host window's live system color scheme before dark-only presentations
    /// (such as `NowPlayingView`) force `.preferredColorScheme(.dark)`, so child sheets
    /// presented under `.system` theme still honor System Light Mode.
    var rechordSystemColorScheme: ColorScheme? {
        get { self[ReChordSystemColorSchemeKey.self] }
        set { self[ReChordSystemColorSchemeKey.self] = newValue }
    }
}

public extension AppThemePreference {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .amoled: return .dark
        }
    }

    func resolvedColorScheme(systemFallback: ColorScheme?) -> ColorScheme? {
        preferredColorScheme ?? systemFallback
    }
}

/// Compact monochrome pill badge for Hi-Res / Lossless / Sample-Rate telemetry.
public struct QualityBadge: View {
    public let text: String
    public let isHiRes: Bool

    public init(text: String, isHiRes: Bool = false) {
        self.text = text
        self.isHiRes = isHiRes
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(isHiRes ? ReChordPalette.hiResGold : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill((isHiRes ? ReChordPalette.hiResGold : Color.primary).opacity(0.12))
            )
    }
}

/// Equal-width ReChord monochrome action buttons (Play / Shuffle Apple Music grammar).
public struct ReChordActionButtonStyle: ButtonStyle {
    public let prominent: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(prominent: Bool) {
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(prominent ? colors.onPrimary : colors.onBackground)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(prominent ? colors.primary : colors.surfaceVariant)
            )
            .overlay {
                if !prominent && colors.isAmoled {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Monochrome Glass / Frosted Chrome (Honors ReChord Palette & Liquid Glass)

public extension View {
    /// Applies ReChord monochrome Liquid Glass button styling on iOS 26+ and clean capsule chrome on iOS 18,
    /// maintaining crisp Light / Dark / AMOLED Black contrast.
    func rechordGlassButton(prominent: Bool = false) -> some View {
        modifier(ReChordGlassButtonModifier(prominent: prominent))
    }

    /// Applies native Liquid Glass surface material on iOS 26+ and frosted `.ultraThinMaterial` on iOS 18,
    /// falling back to a crisp solid surface when `rechordReduceDynamicBlur` is enabled.
    func rechordGlassSurface<S: Shape>(in shape: S) -> some View {
        modifier(ReChordGlassSurfaceModifier(shape: shape))
    }

    /// Applies a circular Liquid Glass effect on iOS 26+ and frosted circular material on iOS 18,
    /// falling back to a crisp solid circle when `rechordReduceDynamicBlur` is enabled.
    func rechordGlassCircle() -> some View {
        modifier(ReChordGlassSurfaceModifier(shape: Circle()))
    }
}

private struct ReChordGlassButtonModifier: ViewModifier {
    let prominent: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    func body(content: Content) -> some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        if #available(iOS 26.0, macOS 26.0, *) {
            if prominent {
                content
                    .buttonStyle(.glassProminent)
                    .tint(colors.primary)
                    .foregroundStyle(colors.onPrimary)
            } else {
                content
                    .buttonStyle(.glass)
                    .tint(colors.primary)
            }
        } else {
            if prominent {
                content
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(colors.primary)
                    .foregroundStyle(colors.onPrimary)
            } else {
                content
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(colors.primary)
            }
        }
    }
}

private struct ReChordGlassSurfaceModifier<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    func body(content: Content) -> some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        if reduceDynamicBlur {
            content
                .background(colors.surfaceVariant, in: shape)
                .overlay(shape.stroke(colors.outline, lineWidth: 0.75))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(
                        colors.isDark ? Color.white.opacity(0.14) : colors.outline,
                        lineWidth: 0.5
                    )
                )
        }
    }
}

/// Container that groups Liquid Glass controls on iOS 26+ and renders transparently on iOS 18.
public struct ReChordGlassContainer<Content: View>: View {
    public let spacing: CGFloat
    private let content: () -> Content

    public init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}
