// SearchView — SearchFieldPill, SearchPillSegmentedControl & SearchPlayingBarsOverlay.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - SearchFieldPill (Android SearchField.kt Parity: 46 pt height, 11 pt radius)

struct SearchFieldPill: View {
    @Binding var text: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding
    let colors: ReChordColors
    let onSubmit: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSubmit) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("search", fallback: "Search"))

            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(colors.onSurfaceVariant))
                .focused(isFocused)
                .font(.system(size: 15))
                .foregroundStyle(colors.onBackground)
                .submitLabel(.search)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit(onSubmit)

            if !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReChordL10n.string("clear_search", fallback: "Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
        .rechordKeepKeyboardOnTap()
    }
}

// MARK: - Sliding Monochrome PillSegmentedControl (Android PillSegmentedControl.kt Parity)

struct SearchPillSegmentedControl<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    let scrollable: Bool
    let reduceMotion: Bool
    let hapticEnabled: Bool
    let colors: ReChordColors

    @Namespace private var pillNamespace

    var body: some View {
        if scrollable {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    segmentedTrack(expandSegments: false)
                        .padding(.horizontal, 16)
                }
                .onChange(of: selection) { _, newValue in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        proxy.scrollTo(newValue.id, anchor: .center)
                    }
                }
            }
        } else {
            segmentedTrack(expandSegments: true)
                .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func segmentedTrack(expandSegments: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item
                Button {
                    guard selection != item else { return }
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        selection = item
                    }
                } label: {
                    Text(label(item))
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? colors.onPrimary : colors.onSurfaceVariant)
                        .lineLimit(1)
                        .padding(.horizontal, expandSegments ? 8 : 14)
                        .frame(maxWidth: expandSegments ? .infinity : nil)
                        .frame(height: 30)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(colors.primary)
                                    .matchedGeometryEffect(id: "rechord.search.pill.thumb", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .id(item.id)
            }
        }
        .padding(3)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(colors.outline.opacity(colors.isAmoled ? 0.85 : 0.45), lineWidth: 0.75)
        )
    }
}

// MARK: - Animated Playing Bars Overlay (52 pt Thumbnail Active Track Indicator)

struct SearchPlayingBarsOverlay: View {
    let isPlaying: Bool
    let cornerRadius: CGFloat
    var size: CGFloat = 52
    var reduceMotion: Bool = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.48))
            if isPlaying && !reduceMotion && !systemReduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: scenePhase != .active)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    HStack(alignment: .bottom, spacing: 2.5) {
                        ForEach(0..<3, id: \.self) { idx in
                            let phase = t * 6.5 + Double(idx) * 1.4
                            let h = 6.0 + 10.0 * (0.5 + 0.5 * sin(phase))
                            Capsule()
                                .fill(Color.white)
                                .frame(width: 3, height: h)
                        }
                    }
                    .frame(height: 18, alignment: .bottom)
                }
            } else {
                HStack(alignment: .bottom, spacing: 2.5) {
                    ForEach([8.0, 12.0, 6.0], id: \.self) { h in
                        Capsule()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 3, height: h)
                    }
                }
                .frame(height: 18, alignment: .bottom)
            }
        }
        .frame(width: size, height: size)
    }
}
