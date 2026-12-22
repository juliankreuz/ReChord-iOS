---
trigger: glob
globs: "ios/**/*.swift, ios/**/*.cpp, ios/**/*.h"
---
# iOS SwiftUI, Audio & Architecture Rules (Pointer)

Canonical iOS rules live inside `ios/` so both Xcode-scoped agents and repo-root agents share a **single source of truth**:

- **Start here (always):** [ios/AGENTS.md](../../ios/AGENTS.md)
- **UI, Theme, 5 Skins, Settings, Menus & Artwork (Canonical):** [ios/docs/UI-SWIFTUI-RULES.md](../../ios/docs/UI-SWIFTUI-RULES.md)
- **Architecture & Swift 6 Concurrency:** [ios/docs/ARCHITECTURE.md](../../ios/docs/ARCHITECTURE.md)
- **Audio, Music Video & C++17 DSP:** [ios/docs/AUDIO-DSP-RULES.md](../../ios/docs/AUDIO-DSP-RULES.md)
- **Data, Keychain, Bookmarks, `.cue`, Add-ons & Backups:** [ios/docs/DATA-NETWORK-LIBRARY.md](../../ios/docs/DATA-NETWORK-LIBRARY.md)
- **Testing, Simulator 3-Way Verification & Release:** [ios/docs/TESTING-AND-RELEASE.md](../../ios/docs/TESTING-AND-RELEASE.md)

Non-negotiable headline constraints (full details in the linked docs):
- Strict monochrome `Theme.kt` Light/Dark/AMOLED palette (no invented purple/violet/indigo or stock blue `.tint`); exact tabs (`Home · Library · Local · Search`, or `Local · Library · Search` in `Local Only`, never Settings tab).
- Authentic 5-skin Now Playing (**Default**, **Vinyl**, **Poster**, **Tape Deck**, **Speaker**), frame-locked HLS Music Video reuse, exact 12-category Settings Hub, exact `SongActionsMenu` order, and unified local + remote artwork loading.
- Lock-free, allocation-free, non-blocking C++17 / `AVAudioEngine` audio callbacks; keep `-fno-fast-math` on `ReChordAnalyzerC`.
- Keep secrets in `KeychainStore`, protect split `.cue` backing files, keep `Localizable.xcstrings` synced across all 20 locales, and verify with Swift Testing + settled Simulator screenshots before claiming done.

> Part of the ReChord docs: see the [Documentation Map](../../AGENTS.md#documentation-map).
