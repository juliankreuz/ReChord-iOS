import Foundation
import Testing
@testable import ReChordNetwork

@Suite("Phase 4 WebDAV PROPFIND XML & Basic Auth")
struct WebDAVTests {

    @Test("WebDAVClient parses RFC 4918 multistatus XML into sorted folders and audio files")
    func webdavPropfindXMLParsing() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/music/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/music/01%20Hi-Res%20Track.flac</D:href>
            <D:propstat>
              <D:prop>
                <D:displayname>01 Hi-Res Track.flac</D:displayname>
                <D:getcontentlength>48123456</D:getcontentlength>
                <D:getcontenttype>audio/flac</D:getcontenttype>
              </D:prop>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/music/SACD/</D:href>
            <D:propstat>
              <D:prop>
                <D:displayname>SACD</D:displayname>
                <D:resourcetype><D:collection/></D:resourcetype>
              </D:prop>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/music/cover.jpg</D:href>
            <D:propstat><D:prop><D:getcontentlength>12000</D:getcontentlength></D:prop></D:propstat>
          </D:response>
        </D:multistatus>
        """
        let baseURL = try #require(URL(string: "https://nas.local/music/"))
        let entries = WebDAVClient.parsePropfindXML(Data(xml.utf8), baseURL: baseURL)

        // Root /music/ excluded; directories sort before files
        #expect(entries.count == 3)
        #expect(entries[0].isDirectory)
        #expect(entries[0].name == "SACD")
        #expect(entries[1].isSupportedAudio)
        #expect(entries[1].contentLength == 48_123_456)
        #expect(!entries[2].isSupportedAudio) // cover.jpg
    }

    @Test("WebDAVClient builds RFC 7617 Basic Authorization header")
    func webdavBasicAuth() {
        let header = WebDAVClient.basicAuthHeader(username: "audio", password: "secret")
        #expect(header == "Basic YXVkaW86c2VjcmV0")
        #expect(WebDAVClient.basicAuthHeader(username: "", password: "") == nil)
    }
}
