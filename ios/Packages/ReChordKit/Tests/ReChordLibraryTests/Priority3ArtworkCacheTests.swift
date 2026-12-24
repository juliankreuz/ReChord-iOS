// ReChordLibraryTests — Regression tests ensuring ArtworkCache never leaks a relative cache dir into CWD.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordLibrary

@Suite("Priority 3 — ArtworkCache Disk Directory Containment")
struct Priority3ArtworkCacheTests {

    @Test("Initializing ArtworkCache does not create ReChordArtworkCache inside current working directory")
    func artworkCacheDoesNotLeakIntoCurrentDirectory() {
        let cwd = FileManager.default.currentDirectoryPath
        let leakedPath = URL(fileURLWithPath: cwd, isDirectory: true)
            .appendingPathComponent("ReChordArtworkCache", isDirectory: true)
            .path

        let existedBefore = FileManager.default.fileExists(atPath: leakedPath)
        let cache = ArtworkCache(maxBytes: 4 * 1024 * 1024, maxCount: 16)
        _ = cache

        if !existedBefore {
            #expect(!FileManager.default.fileExists(atPath: leakedPath))
        }
    }
}
