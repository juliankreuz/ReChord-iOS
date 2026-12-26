// ReChordDesignSystem — Reusable Local Music Sort & Folder Menu Button (Android FrostedFolderMenu parity).
// Displays View/Filter toggles, optional category actions, and compact field-first sort specs where
// tapping the active field flips Asc ↔ Desc and tapping an inactive field applies its default direction.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI

public struct LocalSortMenuButton<ExtraActions: View>: View {
    public let specs: [CompactLocalSortSpec]
    public let activeSort: LocalMusicSort
    public let onSelectSort: (LocalMusicSort) -> Void
    public let supportsGridView: Bool
    public let viewMode: LocalViewMode
    public let onToggleViewMode: (() -> Void)?
    public let showsHiResToggle: Bool
    public let isHiResOnly: Bool
    public let onToggleHiRes: (() -> Void)?
    public let colors: ReChordColors
    public let iconName: String
    public let accessibilityText: String
    private let extraActions: ExtraActions

    public init(
        specs: [CompactLocalSortSpec],
        activeSort: LocalMusicSort,
        onSelectSort: @escaping (LocalMusicSort) -> Void,
        supportsGridView: Bool = false,
        viewMode: LocalViewMode = .list,
        onToggleViewMode: (() -> Void)? = nil,
        showsHiResToggle: Bool = false,
        isHiResOnly: Bool = false,
        onToggleHiRes: (() -> Void)? = nil,
        colors: ReChordColors,
        iconName: String = "ellipsis.circle",
        accessibilityText: String = ReChordL10n.string("local_more_actions", fallback: "More actions"),
        @ViewBuilder extraActions: () -> ExtraActions
    ) {
        self.specs = specs
        self.activeSort = activeSort
        self.onSelectSort = onSelectSort
        self.supportsGridView = supportsGridView
        self.viewMode = viewMode
        self.onToggleViewMode = onToggleViewMode
        self.showsHiResToggle = showsHiResToggle
        self.isHiResOnly = isHiResOnly
        self.onToggleHiRes = onToggleHiRes
        self.colors = colors
        self.iconName = iconName
        self.accessibilityText = accessibilityText
        self.extraActions = extraActions()
    }

    public var body: some View {
        Menu {
            if supportsGridView, let onToggleViewMode {
                Button(action: onToggleViewMode) {
                    let isGrid = viewMode == .grid
                    Label(
                        isGrid
                            ? ReChordL10n.string("switch_to_list_view", fallback: "Switch to list view")
                            : ReChordL10n.string("switch_to_grid_view", fallback: "Switch to grid view"),
                        systemImage: isGrid ? "list.bullet" : "square.grid.2x2"
                    )
                }
            }

            if showsHiResToggle, let onToggleHiRes {
                Button(action: onToggleHiRes) {
                    if isHiResOnly {
                        Label(
                            ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"),
                            systemImage: "checkmark"
                        )
                    } else {
                        Text(ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"))
                    }
                }
            }

            extraActions

            if !specs.isEmpty {
                Section(ReChordL10n.string("sort_library", fallback: "Sort")) {
                    ForEach(specs) { spec in
                        let isActive = spec.matches(activeSort)
                        let labelText = ReChordL10n.string(spec.localizationKey, fallback: spec.fallbackLabel)
                        Button {
                            onSelectSort(spec.nextSort(from: activeSort))
                        } label: {
                            if isActive {
                                Label(
                                    labelText,
                                    systemImage: activeSort.isAscending ? "arrow.up" : "arrow.down"
                                )
                            } else {
                                Text(labelText)
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(colors.onBackground)
        }
        .accessibilityLabel(accessibilityText)
    }
}

public extension LocalSortMenuButton where ExtraActions == EmptyView {
    init(
        specs: [CompactLocalSortSpec],
        activeSort: LocalMusicSort,
        onSelectSort: @escaping (LocalMusicSort) -> Void,
        supportsGridView: Bool = false,
        viewMode: LocalViewMode = .list,
        onToggleViewMode: (() -> Void)? = nil,
        showsHiResToggle: Bool = false,
        isHiResOnly: Bool = false,
        onToggleHiRes: (() -> Void)? = nil,
        colors: ReChordColors,
        iconName: String = "ellipsis.circle",
        accessibilityText: String = ReChordL10n.string("local_more_actions", fallback: "More actions")
    ) {
        self.init(
            specs: specs,
            activeSort: activeSort,
            onSelectSort: onSelectSort,
            supportsGridView: supportsGridView,
            viewMode: viewMode,
            onToggleViewMode: onToggleViewMode,
            showsHiResToggle: showsHiResToggle,
            isHiResOnly: isHiResOnly,
            onToggleHiRes: onToggleHiRes,
            colors: colors,
            iconName: iconName,
            accessibilityText: accessibilityText,
            extraActions: { EmptyView() }
        )
    }
}
