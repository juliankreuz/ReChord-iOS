// ReChordNetworkTests — SMB endpoint parsing and RemoteServerConfig compatibility tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordNetwork

@Suite("SMB & Remote Server Connection Helpers")
struct SettingsRemoteConnectTests {

    @Test("SMBConnectionTester.parseEndpoint parses host, smb URL, UNC path, custom port, IPv6, and strips userinfo")
    func parseSmbEndpoints() throws {
        let bare = try #require(SMBConnectionTester.parseEndpoint("192.168.1.50"))
        #expect(bare.host == "192.168.1.50")
        #expect(bare.port == 445)

        let withScheme = try #require(SMBConnectionTester.parseEndpoint("smb://nas.local:1445/Music"))
        #expect(withScheme.host == "nas.local")
        #expect(withScheme.port == 1445)

        let withBackslash = try #require(SMBConnectionTester.parseEndpoint("\\\\media-server\\lossless"))
        #expect(withBackslash.host == "media-server")
        #expect(withBackslash.port == 445)

        let ipv6 = try #require(SMBConnectionTester.parseEndpoint("[fe80::1]:445"))
        #expect(ipv6.host == "fe80::1")
        #expect(ipv6.port == 445)

        let withUserinfo = try #require(SMBConnectionTester.parseEndpoint("smb://alice:topsecret@nas.local:1445/Music"))
        #expect(withUserinfo.host == "nas.local")
        #expect(withUserinfo.port == 1445)
        #expect(SMBConnectionTester.sanitizeHost("smb://alice:topsecret@nas.local:1445/Music") == "nas.local:1445")
        #expect(!SMBConnectionTester.sanitizeHost("smb://alice:topsecret@nas.local/Music").contains("topsecret"))

        #expect(SMBConnectionTester.parseEndpoint("   ") == nil)
    }

    @Test("RemoteServerConfig decodes legacy JSON without smbShare or smbBasePath")
    func remoteServerConfigBackwardCompatibleDecode() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Home NAS",
          "kind": "smb",
          "baseURL": "smb://192.168.1.10/music",
          "username": "alice",
          "enabled": true
        }
        """
        let decoded = try JSONDecoder().decode(RemoteServerConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "Home NAS")
        #expect(decoded.smbShare == "")
        #expect(decoded.smbBasePath == "")
    }
}
