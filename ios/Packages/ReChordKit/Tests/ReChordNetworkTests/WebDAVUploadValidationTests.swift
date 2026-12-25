// ReChordNetworkTests — Priority 2 unit tests for WebDAV streaming upload sanitization & validation.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordNetwork

@Suite("Priority 2 WebDAV Upload Sanitization & Validation")
struct Priority2WebDAVUploadTests {

    @Test("sanitizedUploadFileName strips traversal paths, slashes, colons, and leading dots")
    func sanitizeUploadFileNames() {
        #expect(WebDAVClient.sanitizedUploadFileName("../../etc/passwd") == "passwd")
        #expect(WebDAVClient.sanitizedUploadFileName("C:\\Music\\01 Track.flac") == "01 Track.flac")
        #expect(WebDAVClient.sanitizedUploadFileName("...hidden.mp3") == "hidden.mp3")
        #expect(WebDAVClient.sanitizedUploadFileName("a:b.wav") == "a_b.wav")
        #expect(WebDAVClient.sanitizedUploadFileName("   ...   ") == "track.bin")
        #expect(WebDAVClient.sanitizedUploadFileName("") == "track.bin")
    }

    @Test("mimeType maps lossless and lossy audio extensions accurately")
    func audioMimeTypes() {
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.FLAC") == "audio/flac")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.mp3") == "audio/mpeg")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.m4a") == "audio/mp4")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.wav") == "audio/wav")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.aiff") == "audio/aiff")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.opus") == "audio/ogg")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.dsf") == "audio/x-dsf")
        #expect(WebDAVClient.mimeType(forAudioFileName: "song.unknown") == "application/octet-stream")
    }

    @Test("uploadFile rejects embedded userinfo and non-HTTP schemes fail-closed")
    func uploadFileRejectsUnsafeURLs() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-webdav-\(UUID().uuidString).flac")
        try Data("fLaC".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let client = WebDAVClient()
        let userInfoURL = try #require(URL(string: "https://user:pass@nas.local/music/"))
        await #expect(throws: WebDAVError.self) {
            _ = try await client.uploadFile(localURL: tempFile, to: userInfoURL)
        }

        let ftpURL = try #require(URL(string: "ftp://nas.local/music/"))
        await #expect(throws: WebDAVError.self) {
            _ = try await client.uploadFile(localURL: tempFile, to: ftpURL)
        }
    }
}
