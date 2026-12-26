// ReChordNetwork — WebDAV (PROPFIND XML + HTTP Basic Auth) & iOS SMBv3 remote library clients.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

public enum RemoteServerProtocol: String, CaseIterable, Identifiable, Codable, Sendable {
    case webdav
    case smb

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .webdav: return "WebDAV (HTTP/HTTPS)"
        case .smb: return "SMB Share (iOS Files)"
        }
    }
}

public struct RemoteServerConfig: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var name: String
    public var kind: RemoteServerProtocol
    public var baseURL: String
    public var smbShare: String
    public var smbBasePath: String
    public var username: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        kind: RemoteServerProtocol,
        baseURL: String,
        smbShare: String = "",
        smbBasePath: String = "",
        username: String = "",
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.smbShare = smbShare
        self.smbBasePath = smbBasePath
        self.username = username
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, baseURL, smbShare, smbBasePath, username, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.kind = try c.decode(RemoteServerProtocol.self, forKey: .kind)
        self.baseURL = try c.decode(String.self, forKey: .baseURL)
        self.smbShare = try c.decodeIfPresent(String.self, forKey: .smbShare) ?? ""
        self.smbBasePath = try c.decodeIfPresent(String.self, forKey: .smbBasePath) ?? ""
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public var keychainAccount: String { "rechord.remote.password.\(id)" }
}

public struct WebDAVEntry: Identifiable, Sendable, Hashable {
    public var id: String { url.absoluteString }
    public let name: String
    public let url: URL
    public let isDirectory: Bool
    public let contentLength: Int64?
    public let contentType: String?

    public init(name: String, url: URL, isDirectory: Bool, contentLength: Int64? = nil, contentType: String? = nil) {
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.contentLength = contentLength
        self.contentType = contentType
    }

    public var isSupportedAudio: Bool {
        guard !isDirectory else { return false }
        let ext = url.pathExtension.lowercased()
        return Self.supportedExtensions.contains(ext)
    }

    public static let supportedExtensions: Set<String> = [
        "flac", "alac", "wav", "aiff", "aif", "m4a", "mp3", "aac", "ogg", "opus", "dsf", "dff", "wv", "ape",
    ]
}

public enum WebDAVError: Error, Sendable {
    case invalidURL
    case httpStatus(Int)
    case parseFailed
    case crossOriginRedirectBlocked
    case responseTooLarge
}

private final class WebDAVRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url,
              let nextURL = request.url,
              nextURL.user == nil,
              nextURL.password == nil,
              let nextHost = nextURL.host,
              ModuleSandboxPolicy.classifyHost(nextHost) != .alwaysBlocked,
              let origScheme = originalURL.scheme?.lowercased(),
              let nextScheme = nextURL.scheme?.lowercased(),
              (nextScheme == "http" || nextScheme == "https") else {
            completionHandler(nil)
            return
        }
        // Block HTTPS -> HTTP scheme downgrade unconditionally.
        if origScheme == "https" && nextScheme != "https" {
            completionHandler(nil)
            return
        }
        // Block cross-origin redirects unconditionally when Authorization was sent OR for state-changing methods (PUT/PROPFIND/etc.).
        if !WebDAVClient.sameOrigin(originalURL, nextURL) {
            let method = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            if task.originalRequest?.value(forHTTPHeaderField: "Authorization") != nil
                || (method != "GET" && method != "HEAD") {
                completionHandler(nil)
                return
            }
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }
}

/// Standards-compliant WebDAV client (RFC 4918 `PROPFIND Depth: 1` + Basic Auth).
public actor WebDAVClient {
    public static let shared = WebDAVClient()

    private let session: URLSession
    private let uploadSession: URLSession
    private let redirectDelegate: WebDAVRedirectDelegate?

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
            self.uploadSession = session
            self.redirectDelegate = nil
        } else {
            let delegate = WebDAVRedirectDelegate()
            self.redirectDelegate = delegate

            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

            let uploadConfig = URLSessionConfiguration.ephemeral
            uploadConfig.httpShouldSetCookies = false
            uploadConfig.httpCookieStorage = nil
            uploadConfig.httpCookieAcceptPolicy = .never
            uploadConfig.urlCache = nil
            uploadConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            uploadConfig.timeoutIntervalForRequest = 60
            uploadConfig.timeoutIntervalForResource = 1800
            self.uploadSession = URLSession(configuration: uploadConfig, delegate: delegate, delegateQueue: nil)
        }
    }

    deinit {
        if redirectDelegate != nil {
            session.finishTasksAndInvalidate()
            uploadSession.finishTasksAndInvalidate()
        }
    }

    public struct Origin: Sendable, Equatable {
        public let scheme: String
        public let host: String
        public let port: Int
    }

    /// Normalizes `(scheme, host, effectivePort)` for http/https URLs; returns `nil` for other schemes or missing hosts.
    public static func normalizedOrigin(for url: URL) -> Origin? {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return nil
        }
        let defaultPort = (scheme == "https") ? 443 : 80
        let port = url.port ?? defaultPort
        return Origin(scheme: scheme, host: host, port: port)
    }

    /// Returns `true` iff `lhs` and `rhs` share the exact same normalized `(scheme, host, port)` origin.
    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let a = normalizedOrigin(for: lhs), let b = normalizedOrigin(for: rhs) else {
            return false
        }
        return a == b
    }

    /// Strips any embedded `user:pass@` userinfo from a WebDAV server URL before persisting to `UserDefaults`.
    public static func sanitizeBaseURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed) else { return trimmed }
        comps.user = nil
        comps.password = nil
        return comps.string ?? trimmed
    }

    public static func basicAuthHeader(username: String, password: String) -> String? {
        guard !username.isEmpty || !password.isEmpty else { return nil }
        let raw = "\(username):\(password)"
        guard let data = raw.data(using: .utf8) else { return nil }
        return "Basic \(data.base64EncodedString())"
    }

    private static let maxPropfindBodyBytes = 16 * 1024 * 1024

    private static func isTransientHTTPStatus(_ code: Int) -> Bool {
        code == 502 || code == 503 || code == 504
    }

    private static func isSkippableSubdirStatus(_ code: Int) -> Bool {
        code == 403 || code == 404 || code == 410
    }

    private static func isTransientNetworkError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut,
             .networkConnectionLost,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .notConnectedToInternet,
             .resourceUnavailable,
             .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }

    private static func directoryVisitKey(for url: URL) -> String {
        guard let origin = normalizedOrigin(for: url) else {
            return url.absoluteString
        }
        // RFC 3986 §6.2.2.1: scheme & host are case-insensitive (already lowercased in origin);
        // POSIX/WebDAV directory paths are case-sensitive.
        let path = normalizePath(url.standardized.path)
        return "\(origin.scheme)://\(origin.host):\(origin.port)\(path)"
    }

    private static func isWithinRootPath(_ candidate: URL, rootPath: String) -> Bool {
        let candidatePath = normalizePath(candidate.standardized.path)
        if rootPath == "/" {
            return true
        }
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private func fetchBoundedPropfind(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        var finished = false
        defer {
            if !finished {
                bytes.task.cancel()
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.httpStatus(0)
        }
        guard (200...299).contains(http.statusCode) || http.statusCode == 207 else {
            return (Data(), http)
        }
        if http.expectedContentLength > Int64(Self.maxPropfindBodyBytes) {
            throw WebDAVError.responseTooLarge
        }
        var data = Data()
        if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(Self.maxPropfindBodyBytes) {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            if data.count >= Self.maxPropfindBodyBytes {
                throw WebDAVError.responseTooLarge
            }
            data.append(byte)
        }
        finished = true
        return (data, http)
    }

    public func listDirectory(
        at url: URL,
        username: String = "",
        password: String = ""
    ) async throws -> [WebDAVEntry] {
        guard let origin = Self.normalizedOrigin(for: url),
              ModuleSandboxPolicy.classifyHost(origin.host) != .alwaysBlocked,
              url.user == nil,
              url.password == nil else {
            throw WebDAVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let auth = Self.basicAuthHeader(username: username, password: password) {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:resourcetype/>
            <d:displayname/>
            <d:getcontentlength/>
            <d:getcontenttype/>
          </d:prop>
        </d:propfind>
        """
        req.httpBody = Data(body.utf8)

        var lastError: Error?
        for attempt in 0...1 {
            try Task.checkCancellation()
            do {
                let (data, http) = try await fetchBoundedPropfind(request: req)
                if (200...299).contains(http.statusCode) || http.statusCode == 207 {
                    return Self.parsePropfindXML(data, baseURL: url)
                }
                let statusError = WebDAVError.httpStatus(http.statusCode)
                if Self.isTransientHTTPStatus(http.statusCode) && attempt == 0 {
                    lastError = statusError
                    continue
                }
                throw statusError
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch let urlErr as URLError where attempt == 0 && Self.isTransientNetworkError(urlErr) {
                lastError = urlErr
                continue
            } catch {
                throw error
            }
        }
        throw lastError ?? WebDAVError.httpStatus(503)
    }

    /// Recursively scans a WebDAV tree via bounded BFS, retrying transient 502/503/504/IO failures once per
    /// directory, enforcing strict `rootURL` origin & path-prefix containment, and skipping inaccessible
    /// subdirectories (403/404/410) without aborting the scan.
    public func listAudioFilesRecursively(
        at rootURL: URL,
        username: String = "",
        password: String = "",
        maxFiles: Int = 10_000,
        maxDirectories: Int = 5_000
    ) async throws -> [WebDAVEntry] {
        guard let origin = Self.normalizedOrigin(for: rootURL),
              ModuleSandboxPolicy.classifyHost(origin.host) != .alwaysBlocked,
              rootURL.user == nil,
              rootURL.password == nil else {
            throw WebDAVError.invalidURL
        }
        let cappedMax = max(1, maxFiles)
        let cappedMaxDirs = max(1, maxDirectories)
        let rootKey = Self.directoryVisitKey(for: rootURL)
        let rootPath = Self.normalizePath(rootURL.standardized.path)
        var dirs: [URL] = [rootURL]
        var cursor = 0
        var queuedKeys: Set<String> = [rootKey]
        var visitedKeys: Set<String> = []
        var foundAudio: [WebDAVEntry] = []
        var seenAudioKeys: Set<String> = []

        while cursor < dirs.count && foundAudio.count < cappedMax && visitedKeys.count < cappedMaxDirs {
            try Task.checkCancellation()
            let dir = dirs[cursor]
            cursor += 1
            let dirKey = Self.directoryVisitKey(for: dir)
            guard visitedKeys.insert(dirKey).inserted else { continue }

            let entries: [WebDAVEntry]
            do {
                entries = try await listDirectory(at: dir, username: username, password: password)
            } catch is CancellationError {
                throw CancellationError()
            } catch WebDAVError.httpStatus(let code) where dirKey != rootKey && Self.isSkippableSubdirStatus(code) {
                continue
            } catch {
                throw error
            }

            for entry in entries {
                guard Self.sameOrigin(entry.url, rootURL),
                      Self.isWithinRootPath(entry.url, rootPath: rootPath) else {
                    continue
                }
                if entry.isDirectory {
                    let subKey = Self.directoryVisitKey(for: entry.url)
                    if queuedKeys.count < cappedMaxDirs && !visitedKeys.contains(subKey) && queuedKeys.insert(subKey).inserted {
                        dirs.append(entry.url)
                    }
                } else if entry.isSupportedAudio {
                    if seenAudioKeys.insert(entry.url.absoluteString).inserted {
                        foundAudio.append(entry)
                        if foundAudio.count >= cappedMax {
                            break
                        }
                    }
                }
            }
        }
        return foundAudio
    }

    /// Sanitizes an upload filename to prevent path traversal (`/` / `\` / `..`) or empty segments.
    public static func sanitizedUploadFileName(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\\", with: "/")
        let leaf = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""
        var cleaned = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = cleaned.first, first == "." || first.isWhitespace {
            cleaned.removeFirst()
        }
        cleaned = cleaned
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "track.bin" : cleaned
    }

    public static func mimeType(forAudioFileName fileName: String) -> String {
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case "flac": return "audio/flac"
        case "mp3": return "audio/mpeg"
        case "m4a", "mp4": return "audio/mp4"
        case "wav": return "audio/wav"
        case "aif", "aiff": return "audio/aiff"
        case "ogg", "opus": return "audio/ogg"
        case "webm": return "audio/webm"
        case "dsf", "dff": return "audio/x-dsf"
        default: return "application/octet-stream"
        }
    }

    /// Streams a local audio file via RFC 4918 HTTP `PUT` to a configured WebDAV directory.
    /// Enforces strict same-origin validation and rejects embedded credentials, SSRF metadata hosts, or path traversal.
    @discardableResult
    public func uploadFile(
        localURL: URL,
        to directoryURL: URL,
        fileName: String? = nil,
        username: String = "",
        password: String = ""
    ) async throws -> URL {
        guard let origin = Self.normalizedOrigin(for: directoryURL),
              ModuleSandboxPolicy.classifyHost(origin.host) != .alwaysBlocked,
              directoryURL.user == nil,
              directoryURL.password == nil else {
            throw WebDAVError.invalidURL
        }
        let safeName = Self.sanitizedUploadFileName(fileName ?? localURL.lastPathComponent)
        let dirWithSlash: URL
        if directoryURL.absoluteString.hasSuffix("/") {
            dirWithSlash = directoryURL
        } else {
            dirWithSlash = directoryURL.appendingPathComponent("", isDirectory: true)
        }
        let destURL = dirWithSlash.appendingPathComponent(safeName, isDirectory: false)
        guard Self.sameOrigin(destURL, directoryURL),
              destURL.user == nil,
              destURL.password == nil else {
            throw WebDAVError.invalidURL
        }

        var req = URLRequest(url: destURL)
        req.httpMethod = "PUT"
        req.setValue(Self.mimeType(forAudioFileName: safeName), forHTTPHeaderField: "Content-Type")
        if let auth = Self.basicAuthHeader(username: username, password: password) {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (_, response) = try await uploadSession.upload(for: req, fromFile: localURL)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.httpStatus(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpStatus(http.statusCode)
        }
        return destURL
    }

    /// Parses RFC 4918 WebDAV `multistatus` XML into sorted directories and audio files.
    public static func parsePropfindXML(_ data: Data, baseURL: URL) -> [WebDAVEntry] {
        let delegate = WebDAVXMLDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }

        let basePathNormalized = normalizePath(baseURL.path)
        return delegate.entries
            .filter { normalizePath($0.url.path) != basePathNormalized }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory && !b.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private static func normalizePath(_ path: String) -> String {
        var trimmed = path.isEmpty ? "/" : path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    public static func song(from entry: WebDAVEntry, server: RemoteServerConfig) -> Song {
        let stem = entry.url.deletingPathExtension().lastPathComponent
        let ext = entry.url.pathExtension.uppercased()
        return Song(
            videoId: "webdav:\(entry.url.absoluteString)",
            title: stem.isEmpty ? entry.name : stem,
            artist: server.name,
            albumName: entry.url.deletingLastPathComponent().lastPathComponent,
            sourceKind: .webdav,
            codecName: ext.isEmpty ? "AUDIO" : ext
        )
    }
}

private final class WebDAVXMLDelegate: NSObject, XMLParserDelegate {
    let baseURL: URL
    var entries: [WebDAVEntry] = []

    private var inResponse = false
    private var inPropstat = false
    private var currentElement = ""
    private var buffer = ""
    private var href: String = ""
    private var displayName: String = ""
    private var isCollection = false
    private var contentLength: Int64?
    private var contentType: String?

    // Scoped to the active <propstat> so a 404 propstat never overwrites valid 200 metadata.
    private var propStatus: String?
    private var propDisplayName: String?
    private var propIsCollection = false
    private var propContentLength: Int64?
    private var propContentType: String?

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        currentElement = local
        buffer = ""

        if local == "response" {
            inResponse = true
            inPropstat = false
            href = ""
            displayName = ""
            isCollection = false
            contentLength = nil
            contentType = nil
        } else if inResponse && local == "propstat" {
            inPropstat = true
            propStatus = nil
            propDisplayName = nil
            propIsCollection = false
            propContentLength = nil
            propContentType = nil
        } else if inResponse && local == "collection" {
            if inPropstat {
                propIsCollection = true
            } else {
                isCollection = true
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inResponse else { return }
        buffer += string
    }

    private static func isPropstatSuccess(_ status: String?) -> Bool {
        guard let status, !status.isEmpty else { return true }
        // Standard RFC 4918 status line: "HTTP/1.1 200 OK"
        let parts = status.split(whereSeparator: { $0.isWhitespace })
        if parts.count >= 2, let code = Int(parts[1]) {
            return (200...299).contains(code)
        }
        return status.contains(" 200")
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        guard inResponse else { return }
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch local {
        case "href":
            if !inPropstat {
                href = trimmed
            }
        case "status":
            if inPropstat {
                propStatus = trimmed
            }
        case "displayname":
            if inPropstat {
                if !trimmed.isEmpty { propDisplayName = trimmed }
            } else if !trimmed.isEmpty {
                displayName = trimmed
            }
        case "getcontentlength":
            if let len = Int64(trimmed), len >= 0 {
                if inPropstat { propContentLength = len } else { contentLength = len }
            }
        case "getcontenttype":
            if !trimmed.isEmpty {
                if inPropstat { propContentType = trimmed } else { contentType = trimmed }
            }
        case "propstat":
            if Self.isPropstatSuccess(propStatus) {
                if let name = propDisplayName, !name.isEmpty { displayName = name }
                if propIsCollection { isCollection = true }
                if let len = propContentLength { contentLength = len }
                if let ct = propContentType { contentType = ct }
            }
            inPropstat = false
        case "response":
            inResponse = false
            inPropstat = false
            // Enforce strict same-origin pinning & reject embedded userinfo to prevent credential exfiltration.
            if let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
               WebDAVClient.sameOrigin(resolved, baseURL),
               resolved.user == nil,
               resolved.password == nil {
                let fallbackName = resolved.lastPathComponent.removingPercentEncoding ?? resolved.lastPathComponent
                let name = displayName.isEmpty ? fallbackName : displayName
                entries.append(
                    WebDAVEntry(
                        name: name,
                        url: resolved,
                        isDirectory: isCollection || href.hasSuffix("/"),
                        contentLength: contentLength,
                        contentType: contentType
                    )
                )
            }
        default:
            break
        }
        currentElement = ""
        buffer = ""
    }
}

/// MainActor observable store for configured WebDAV and SMB servers (secrets in iOS Keychain).
@MainActor
@Observable
public final class RemoteLibraryStore {
    private static let serversKey = "rechord.remote.servers.v1"

    public private(set) var servers: [RemoteServerConfig] = []
    private let keychain = KeychainStore()
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.serversKey),
           case .loaded(let decoded, _) = ReChordPersistenceCodable.decodeLossyArray(RemoteServerConfig.self, from: data) {
            self.servers = decoded.map { cfg in
                var clean = cfg
                clean.baseURL = WebDAVClient.sanitizeBaseURL(cfg.baseURL)
                return clean
            }
        }
    }

    public func saveServer(_ config: RemoteServerConfig, password: String) {
        var sanitized = config
        sanitized.baseURL = WebDAVClient.sanitizeBaseURL(config.baseURL)
        if let idx = servers.firstIndex(where: { $0.id == sanitized.id }) {
            servers[idx] = sanitized
        } else {
            servers.append(sanitized)
        }
        if password.isEmpty {
            try? keychain.remove(account: sanitized.keychainAccount)
        } else {
            try? keychain.setString(password, forAccount: sanitized.keychainAccount)
        }
        persist()
    }

    /// Stateless, origin-pinned playback resolver for `.webdav` songs (no closure-chaining or credential leakage).
    public func resolveWebDAVPlayback(for song: Song) -> (url: URL, headers: [String: String], serverName: String)? {
        guard song.sourceKind == .webdav,
              song.videoId.hasPrefix("webdav:"),
              let rawURL = URL(string: String(song.videoId.dropFirst("webdav:".count))),
              WebDAVClient.normalizedOrigin(for: rawURL) != nil,
              rawURL.user == nil,
              rawURL.password == nil else {
            return nil
        }
        let rawPath = Self.normalizedPathPrefix(rawURL.standardized.path)
        var bestMatch: (server: RemoteServerConfig, prefixLength: Int)?
        for server in servers where server.kind == .webdav && server.enabled {
            guard let serverURL = URL(string: server.baseURL),
                  WebDAVClient.sameOrigin(rawURL, serverURL) else {
                continue
            }
            let basePath = Self.normalizedPathPrefix(serverURL.standardized.path)
            let matchesPrefix = (basePath == "/")
                || (rawPath == basePath)
                || rawPath.hasPrefix(basePath + "/")
            guard matchesPrefix else { continue }
            if bestMatch == nil || basePath.count > bestMatch!.prefixLength {
                bestMatch = (server, basePath.count)
            }
        }
        guard let matched = bestMatch?.server else { return nil }
        return (url: rawURL, headers: streamHeaders(for: matched), serverName: matched.name)
    }

    public func removeServer(id: String) {
        if let existing = servers.first(where: { $0.id == id }) {
            try? keychain.remove(account: existing.keychainAccount)
        }
        servers.removeAll { $0.id == id }
        persist()
    }

    public func password(for server: RemoteServerConfig) -> String {
        (try? keychain.string(forAccount: server.keychainAccount)) ?? ""
    }

    public func streamHeaders(for server: RemoteServerConfig) -> [String: String] {
        let pass = password(for: server)
        if let auth = WebDAVClient.basicAuthHeader(username: server.username, password: pass) {
            return ["Authorization": auth]
        }
        return [:]
    }

    private static func normalizedPathPrefix(_ path: String) -> String {
        var trimmed = path.isEmpty ? "/" : path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }
}
