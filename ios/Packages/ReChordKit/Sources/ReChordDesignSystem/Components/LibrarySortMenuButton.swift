// ReChordUI — Dynamic data-driven Sort menu button matching Android sort menu parity.
// Displays only applicable fields that vary in the active dataset, preserves saved active sort,
// and uses "Name" instead of "Title" on Artists, Album Artists, Subscriptions, Genres, and Folders.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI

public struct LibrarySortMenuButton: View {
    public let scope: LibrarySortScope
    public let availableFields: [LibrarySortField]
    @Binding public var selection: LibrarySortOption
    public let colors: ReChordColors

    public init(
        scope: LibrarySortScope,
        availableFields: [LibrarySortField],
        selection: Binding<LibrarySortOption>,
        colors: ReChordColors
    ) {
        self.scope = scope
        self.availableFields = availableFields
        self._selection = selection
        self.colors = colors
    }

    public var body: some View {
        Menu {
            Section("Sort By") {
                ForEach(availableFields) { field in
                    Button {
                        if selection.field == field {
                            selection = LibrarySortOption(
                                field: field,
                                direction: selection.direction.toggled
                            )
                        } else {
                            selection = LibrarySortOption(
                                field: field,
                                direction: field.defaultDirection
                            )
                        }
                    } label: {
                        if selection.field == field {
                            Label(
                                field.displayName(for: scope),
                                systemImage: selection.direction == .ascending ? "arrow.up" : "arrow.down"
                            )
                        } else {
                            Text(field.displayName(for: scope))
                        }
                    }
                }
            }

            Divider()

            Button {
                selection = LibrarySortOption(
                    field: selection.field,
                    direction: selection.direction.toggled
                )
            } label: {
                Label(
                    selection.direction == .ascending ? "Descending" : "Ascending",
                    systemImage: selection.direction == .ascending ? "arrow.down" : "arrow.up"
                )
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(colors.onBackground)
        }
        .accessibilityLabel("Sort \(selection.field.displayName(for: scope))")
    }
}
