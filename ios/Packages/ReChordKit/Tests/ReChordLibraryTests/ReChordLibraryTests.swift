import CoreGraphics
import Foundation
import Testing
import ReChordCore
@testable import ReChordLibrary

@Suite("ReChordLibrary Parsers")
struct ReChordLibraryTests {

    @Test("CUE sheet parser splits multi-track album image with 75 fps CD frames")
    func cueSheetParsing() {
        let cue = """
        REM DATE 1973
        PERFORMER "Pink Floyd"
        TITLE "The Dark Side of the Moon"
        FILE "DarkSide.flac" WAVE
          TRACK 01 AUDIO
            TITLE "Speak to Me"
            PERFORMER "Pink Floyd"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Breathe (In the Air)"
            INDEX 01 01:07:37
          TRACK 03 AUDIO
            TITLE "On the Run"
            INDEX 01 03:56:00
        """

        let parsed = CueSheetParser.parse(cue)
        #expect(parsed.albumTitle == "The Dark Side of the Moon")
        #expect(parsed.albumPerformer == "Pink Floyd")
        #expect(parsed.year == 1973)
        #expect(parsed.tracks.count == 3)

        #expect(parsed.tracks[0].title == "Speak to Me")
        #expect(parsed.tracks[0].startSeconds == 0.0)
        #expect(abs((parsed.tracks[0].endSeconds ?? 0) - (67.0 + 37.0 / 75.0)) < 1e-4)

        #expect(parsed.tracks[1].title == "Breathe (In the Air)")
        #expect(parsed.tracks[1].performer == "Pink Floyd") // inherits album performer
        #expect(abs(parsed.tracks[1].startSeconds - (67.0 + 37.0 / 75.0)) < 1e-4)
        #expect(abs((parsed.tracks[1].endSeconds ?? 0) - 236.0) < 1e-4)

        #expect(parsed.tracks[2].endSeconds == nil)
    }

    @Test("M3U8 parser extracts EXTINF duration, title, and locations")
    func m3u8Parsing() {
        let m3u = """
        #EXTM3U
        #EXTINF:245,Daft Punk - Giorgio by Moroder
        /Music/RAM/03 - Giorgio by Moroder.flac
        #EXTINF:-1,Live Radio
        https://stream.example.com/hi-res
        """

        let entries = PlaylistParser.parseM3U(m3u)
        #expect(entries.count == 2)
        #expect(entries[0].title == "Daft Punk - Giorgio by Moroder")
        #expect(entries[0].durationSeconds == 245)
        #expect(entries[0].location == "/Music/RAM/03 - Giorgio by Moroder.flac")
        #expect(entries[1].durationSeconds == nil)
    }

    @Test("PLS parser sorts numbered entries and extracts titles and lengths")
    func plsParsing() {
        let pls = """
        [playlist]
        File2=track2.flac
        Title2=Second Track
        Length2=180
        File1=track1.flac
        Title1=First Track
        Length1=210
        NumberOfEntries=2
        """

        let entries = PlaylistParser.parsePLS(pls)
        #expect(entries.count == 2)
        #expect(entries[0].location == "track1.flac")
        #expect(entries[0].title == "First Track")
        #expect(entries[0].durationSeconds == 210)
        #expect(entries[1].location == "track2.flac")
    }

    @Test("ArtworkCache upgrades tiny Googleusercontent thumbnails and leaves external URLs intact")
    func artworkURLNormalization() {
        let tinyYT = URL(string: "https://lh3.googleusercontent.com/abc123=w60-h60-l90-rj")!
        let medium = ArtworkCache.normalizedRemoteURL(tinyYT, targetPixels: 320)
        #expect(medium.absoluteString == "https://lh3.googleusercontent.com/abc123=w544-h544-l90-rj")

        let large = ArtworkCache.normalizedRemoteURL(tinyYT, targetPixels: 720)
        #expect(large.absoluteString == "https://lh3.googleusercontent.com/abc123=w720-h720-l90-rj")

        let shortSuffix = URL(string: "https://yt3.ggpht.com/xyz=s60-c-k-c0x00ffffff-no-rj")!
        let small = ArtworkCache.normalizedRemoteURL(shortSuffix, targetPixels: 128)
        #expect(small.absoluteString == "https://yt3.ggpht.com/xyz=w256-h256-l90-rj")

        let external = URL(string: "https://cdn.example.com/covers/album.jpg?size=60")!
        #expect(ArtworkCache.normalizedRemoteURL(external, targetPixels: 512) == external)
    }

    @Test("ArtworkCache extracts darkened artwork tint preserving chromatic bias without purple bias")
    func artworkTintExtraction() {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        // Fill with vivid crimson/red artwork
        ctx.setFillColor(red: 0.85, green: 0.15, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = ctx.makeImage()!

        let sample = ArtworkCache.extractTintSample(from: image)
        #expect(sample.primaryRed > sample.primaryGreen)
        #expect(sample.primaryRed > sample.primaryBlue)
        // Luminance must stay dark-washed so white Now Playing chrome stays legible
        let primaryLum = 0.299 * sample.primaryRed + 0.587 * sample.primaryGreen + 0.114 * sample.primaryBlue
        #expect(primaryLum <= 0.30)

        // Neutral fallback must be charcoal-neutral, never purple
        #expect(abs(ArtworkTintSample.neutral.primaryRed - ArtworkTintSample.neutral.primaryBlue) < 0.05)
    }

    @Test("LocalLibraryScanner discovers nested folders, resolves M3U8 playlists, and reports scan progress")
    func localLibraryScannerDirectoriesPlaylistsAndProgress() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_scanner_test_\(UUID().uuidString)", isDirectory: true)
        let jazzDir = root.appendingPathComponent("Jazz", isDirectory: true)
        let elecDir = root.appendingPathComponent("Electronic", isDirectory: true)
        try FileManager.default.createDirectory(at: jazzDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elecDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let wavData = Self.makeSilentPCM16Wav(sampleRate: 44_100, channels: 2, frameCount: 4_410)
        let jazzFile = jazzDir.appendingPathComponent("01_Blue.wav")
        let elecFile = elecDir.appendingPathComponent("02_Pulse.wav")
        try wavData.write(to: jazzFile)
        try wavData.write(to: elecFile)

        let playlistFile = root.appendingPathComponent("Favorites.m3u8")
        let m3u8Content = """
        #EXTM3U
        #EXTINF:1,Blue
        Jazz/01_Blue.wav
        #EXTINF:1,Pulse
        Electronic/02_Pulse.wav
        """
        try m3u8Content.write(to: playlistFile, atomically: true, encoding: .utf8)

        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [(Int, Int)] = []
            func append(_ pair: (Int, Int)) {
                lock.lock()
                events.append(pair)
                lock.unlock()
            }
            var snapshot: [(Int, Int)] {
                lock.lock()
                defer { lock.unlock() }
                return events
            }
        }
        let box = ProgressBox()

        let scanner = LocalLibraryScanner()
        let result = await scanner.scan(folderURLs: [root]) { processed, total in
            box.append((processed, total))
        }

        #expect(result.songs.count == 2)
        #expect(result.directories.count == 2)
        #expect(Set(result.directories.map(\.name)) == Set(["Jazz", "Electronic"]))
        #expect(result.playlists.count == 1)
        #expect(result.playlists.first?.name == "Favorites")
        #expect(result.playlists.first?.songs.count == 2)

        let progressEvents = box.snapshot
        #expect(!progressEvents.isEmpty)
        #expect(progressEvents.first?.0 == 0)
        #expect(progressEvents.first?.1 == 2)
        #expect(progressEvents.last?.0 == 2)
        #expect(progressEvents.last?.1 == 2)
    }

    @Test("ArtworkCache bucket quantization & synchronous RAM cache lookup")
    func artworkCacheBucketAndSyncLookup() {
        // Stable pixel buckets prevent cache misses when rotating Portrait ↔ Landscape
        #expect(ArtworkCache.cacheBucketPixels(for: 110) == 256)
        #expect(ArtworkCache.cacheBucketPixels(for: 256) == 256)
        #expect(ArtworkCache.cacheBucketPixels(for: 310) == 512)
        #expect(ArtworkCache.cacheBucketPixels(for: 512) == 512)
        #expect(ArtworkCache.cacheBucketPixels(for: 620) == 1024)
        #expect(ArtworkCache.cacheBucketPixels(for: 1400) == 1024)

        let cache = ArtworkCache(maxBytes: 4 * 1024 * 1024, maxCount: 16)
        let fakeURL = URL(string: "https://example.com/art=w120-h120")
        #expect(cache.cachedThumbnailSync(forAudioURL: nil, remoteURL: fakeURL, maxPixelSize: 512) == nil)
    }

    @Test("BookmarkedFolder decodes legacy JSON without includeSubfolders or isBuiltInDocuments")
    func bookmarkedFolderLegacyDecoding() throws {
        let legacyJSON = """
        {
            "id": "legacy-1",
            "displayName": "Hi-Res FLAC",
            "bookmarkData": ""
        }
        """
        let decoded = try JSONDecoder().decode(BookmarkedFolder.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == "legacy-1")
        #expect(decoded.displayName == "Hi-Res FLAC")
        #expect(decoded.includeSubfolders == true)
        #expect(decoded.isBuiltInDocuments == false)

        let builtIn = BookmarkedFolder.builtInDocuments(displayName: "On My iPhone › ReChord", includeSubfolders: false)
        let roundTripped = try JSONDecoder().decode(BookmarkedFolder.self, from: JSONEncoder().encode(builtIn))
        #expect(roundTripped.isBuiltInDocuments == true)
        #expect(roundTripped.id == BookmarkedFolder.builtInDocumentsID)
        #expect(roundTripped.includeSubfolders == false)
    }

    @Test("LocalExcludedTarget respects includeSubfolders and avoids false prefix matches")
    func excludedTargetPathMatching() {
        let recursive = LocalExcludedTarget(standardizedPath: "/Audio/VoiceMemos/", includeSubfolders: true)
        #expect(recursive.excludes(fileURL: URL(fileURLWithPath: "/Audio/VoiceMemos/note.wav")))
        #expect(recursive.excludes(fileURL: URL(fileURLWithPath: "/Audio/VoiceMemos/2026/note.wav")))
        #expect(!recursive.excludes(fileURL: URL(fileURLWithPath: "/Audio/VoiceMemosBackup/track.wav")))
        #expect(!recursive.excludes(fileURL: URL(fileURLWithPath: "/Audio/track.wav")))

        let shallow = LocalExcludedTarget(standardizedPath: "/Audio/VoiceMemos", includeSubfolders: false)
        #expect(shallow.excludes(fileURL: URL(fileURLWithPath: "/Audio/VoiceMemos/note.wav")))
        #expect(!shallow.excludes(fileURL: URL(fileURLWithPath: "/Audio/VoiceMemos/2026/note.wav")))
    }

    @Test("LocalLibraryScanner honors includeSubfolders, excludedTargets, minDurationSeconds, and deduplicates overlapping targets")
    func localLibraryScannerTargetsExclusionsAndMinDuration() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_scanner_modes_\(UUID().uuidString)", isDirectory: true)
        let keptSub = root.appendingPathComponent("Albums", isDirectory: true)
        let excludedSub = root.appendingPathComponent("VoiceMemos", isDirectory: true)
        try FileManager.default.createDirectory(at: keptSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excludedSub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let longWav = Self.makeSilentPCM16Wav(sampleRate: 44_100, channels: 1, frameCount: 44_100 * 3) // 3.0s
        let shortWav = Self.makeSilentPCM16Wav(sampleRate: 44_100, channels: 1, frameCount: 44_100 * 1) // 1.0s

        try longWav.write(to: root.appendingPathComponent("RootTrack.wav"))
        try shortWav.write(to: root.appendingPathComponent("ShortBeep.wav"))
        try longWav.write(to: keptSub.appendingPathComponent("AlbumTrack.wav"))
        try longWav.write(to: excludedSub.appendingPathComponent("MemoTrack.wav"))

        let scanner = LocalLibraryScanner()

        // 1. includeSubfolders == false: only root files scanned
        let shallowResult = await scanner.scan(
            targets: [LocalScanTarget(url: root, includeSubfolders: false)],
            excludedTargets: [],
            minDurationSeconds: 0
        )
        #expect(Set(shallowResult.songs.map(\.title)) == Set(["RootTrack", "ShortBeep"]))

        // 2. Recursive + excluded VoiceMemos + minDurationSeconds == 2 + overlapping target deduplication
        let filteredResult = await scanner.scan(
            targets: [
                LocalScanTarget(url: root, includeSubfolders: true),
                LocalScanTarget(url: keptSub, includeSubfolders: true),
            ],
            excludedTargets: [LocalExcludedTarget(url: excludedSub, includeSubfolders: true)],
            minDurationSeconds: 2
        )
        #expect(filteredResult.songs.count == 2)
        #expect(Set(filteredResult.songs.map(\.title)) == Set(["RootTrack", "AlbumTrack"]))
    }

    @Test("LocalLibraryStore persists scan modes, migrates legacy bookmarks, and resets cleanly on clearIndex")
    @MainActor
    func localLibraryStoreScanModeLifecycle() throws {
        let suiteName = "rechord.localstore.modes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh install starts unconfigured
        let fresh = LocalLibraryStore(defaults: defaults)
        #expect(fresh.scanMode == .notConfigured)
        #expect(!fresh.isConfigured)

        // Calling refresh while notConfigured stays unconfigured and does not start scanning
        fresh.refresh()
        #expect(!fresh.isScanning)
        #expect(fresh.scanMode == .notConfigured)

        // Applying specific folders selection persists across reloads
        let folder = BookmarkedFolder.builtInDocuments(displayName: "On My iPhone › ReChord", includeSubfolders: false)
        let excluded = BookmarkedFolder(id: "excl-1", displayName: "VoiceMemos", bookmarkData: Data(), includeSubfolders: true)
        fresh.applyFolderSelection(mode: .specificFolders, folders: [folder], excluded: [excluded])
        fresh.cancelScan()

        let reloaded = LocalLibraryStore(defaults: defaults)
        #expect(reloaded.scanMode == .specificFolders)
        #expect(reloaded.isConfigured)
        #expect(reloaded.bookmarkedFolders.count == 1)
        #expect(reloaded.bookmarkedFolders.first?.includeSubfolders == false)
        #expect(reloaded.excludedFolders.count == 1)

        // startScanAll switches mode to .allFolders and persists
        reloaded.startScanAll()
        reloaded.cancelScan()
        let reloadedAll = LocalLibraryStore(defaults: defaults)
        #expect(reloadedAll.scanMode == .allFolders)

        // Removing the last folder in specificFolders resets cleanly back to .notConfigured
        reloadedAll.applyFolderSelection(mode: .specificFolders, folders: [folder], excluded: [])
        reloadedAll.cancelScan()
        reloadedAll.removeFolders(ids: [folder.id])
        #expect(reloadedAll.scanMode == .notConfigured)
        #expect(!reloadedAll.isConfigured)
        #expect(reloadedAll.bookmarkedFolders.isEmpty)

        // Re-configure and verify clearIndex resets back to .notConfigured
        reloadedAll.applyFolderSelection(mode: .allFolders, folders: [folder], excluded: [excluded])
        reloadedAll.clearIndex()
        #expect(reloadedAll.scanMode == .notConfigured)
        #expect(!reloadedAll.isConfigured)
        #expect(reloadedAll.bookmarkedFolders.isEmpty)
        #expect(reloadedAll.excludedFolders.isEmpty)

        let afterClear = LocalLibraryStore(defaults: defaults)
        #expect(afterClear.scanMode == .notConfigured)

        // Legacy migration: existing bookmarkedFolders without saved scanMode auto-migrates to .allFolders
        let legacySuite = "rechord.localstore.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite) ?? .standard
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        let legacyBookmarks = [BookmarkedFolder(id: "old-1", displayName: "Music", bookmarkData: Data())]
        legacyDefaults.set(try JSONEncoder().encode(legacyBookmarks), forKey: "rechord.library.folderBookmarks")

        let migrated = LocalLibraryStore(defaults: legacyDefaults)
        #expect(migrated.scanMode == .allFolders)
        #expect(migrated.isConfigured)
    }

    private static func makeSilentPCM16Wav(sampleRate: UInt32, channels: UInt16, frameCount: UInt32) -> Data {
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataSize = frameCount * UInt32(blockAlign)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: chunkSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        withUnsafeBytes(of: UInt32(16).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { data.append(contentsOf: $0) } // PCM
        withUnsafeBytes(of: channels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
