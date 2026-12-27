// Listen Together Party supporting UI components & 6-box room code field.
import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Listen Together Supporting Components

struct PartyServerHealthRow: View {
    let health: PartyServerHealth
    let colors: ReChordColors

    private var statusTitle: String {
        switch health {
        case .unknown, .checking:
            return "Checking server…"
        case .online(let latencyMs, let isFallback):
            return isFallback
                ? "Online (fallback) · \(latencyMs) ms"
                : "Online · \(latencyMs) ms"
        case .offline:
            return "Offline"
        }
    }

    private var dotColor: Color {
        switch health {
        case .unknown, .checking:
            return colors.onSurfaceVariant
        case .online(_, let isFallback):
            return isFallback ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.20, green: 0.78, blue: 0.35)
        case .offline:
            return ReChordPalette.accentRed
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if case .checking = health {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 10, height: 10)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text("Party server")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                Text(statusTitle)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
            }

            Spacer(minLength: 8)

            Image(systemName: "arrow.clockwise")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

struct PartyServerConnectionBadge: View {
    let state: PartyServerConnectionState
    let colors: ReChordColors

    private var text: String {
        switch state {
        case .checking:
            return "Checking custom server…"
        case .defaultOnline(let ms):
            return "Default server online · \(ms) ms"
        case .customOnline(let ms):
            return "Custom server connected · \(ms) ms"
        case .customFallback(let ms):
            return "Custom server unreachable — using fallback · \(ms) ms"
        case .offline:
            return "Server unreachable"
        }
    }

    private var tint: Color {
        switch state {
        case .checking:
            return colors.onSurfaceVariant
        case .defaultOnline, .customOnline:
            return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .customFallback:
            return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .offline:
            return ReChordPalette.accentRed
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(2)
        }
    }
}

struct GlowingPartyAvatar: View {
    let avatarURL: URL?
    let displayName: String
    let reduceMotion: Bool
    let colors: ReChordColors

    @State private var breathing = false

    private var initial: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.primary.opacity(breathing ? 0.14 : 0.05))
                .frame(width: 118, height: 118)
                .scaleEffect(breathing ? 1.09 : 0.94)

            Circle()
                .stroke(colors.primary.opacity(breathing ? 0.28 : 0.12), lineWidth: 1.25)
                .frame(width: 96, height: 96)
                .scaleEffect(breathing ? 1.04 : 0.98)

            ZStack {
                Circle()
                    .fill(colors.surfaceVariant)
                fallbackGlyph
                if let avatarURL {
                    SongArtworkView(
                        remoteURL: avatarURL,
                        size: 78,
                        cornerRadius: 39,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false
                    )
                }
            }
            .frame(width: 78, height: 78)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(colors.outline, lineWidth: 1)
            )
        }
        .onAppear {
            guard !reduceMotion else {
                breathing = false
                return
            }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                withAnimation(.default) { breathing = false }
            }
        }
    }

    @ViewBuilder
    private var fallbackGlyph: some View {
        if !initial.isEmpty {
            Text(initial)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(colors.onBackground)
        } else {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(colors.onBackground)
        }
    }
}

struct PartyMemberAvatar: View {
    let name: String
    let avatarURL: URL?
    let colors: ReChordColors

    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.background.opacity(0.75))
            Text(initial)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(colors.onBackground)
            if let avatarURL {
                SongArtworkView(
                    remoteURL: avatarURL,
                    size: 32,
                    cornerRadius: 16,
                    showsPlaceholderSymbol: false,
                    placeholderColor: .clear,
                    showBorder: false
                )
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(Circle())
        .overlay(Circle().stroke(colors.outline, lineWidth: 0.75))
    }
}

// MARK: - 6-Box Party Code Field (Android PartyCodeField Parity)

struct PartyCodeField: View {
    @Binding var code: String
    let colors: ReChordColors
    @FocusState private var isFocused: Bool

    private let length = ListenTogetherStore.codeLength

    var body: some View {
        ZStack {
            TextField("", text: Binding(
                get: { code },
                set: { newValue in
                    let filtered = newValue
                        .uppercased()
                        .filter { $0.isLetter || $0.isNumber }
                    code = String(filtered.prefix(length))
                }
            ))
            .focused($isFocused)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters)
            .keyboardType(.asciiCapable)
            #endif
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)

            HStack(spacing: 8) {
                ForEach(0..<length, id: \.self) { index in
                    let chars = Array(code)
                    let char = index < chars.count ? String(chars[index]) : ""
                    let isActive = isFocused && (index == min(chars.count, length - 1))

                    Text(char)
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isActive ? colors.primary : colors.outline, lineWidth: isActive ? 1.8 : 0.9)
                        )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isFocused = true
            }
        }
        .rechordKeepKeyboardOnTap()
        .onAppear {
            isFocused = true
        }
    }
}
