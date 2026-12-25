// ReChordNetwork — Sandboxed JavaScript module runtime powered by Apple JavaScriptCore.
// Replaces QuickJS on iOS with zero third-party C dependencies and strict SSRF URL filtering.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Darwin
import Foundation
import JavaScriptCore
import Synchronization

public enum ModuleSandboxError: Error, LocalizedError, Sendable {
    case moduleNotLoaded(String)
    case evaluationFailed(String)
    case blockedURL(String)
    case invalidReturnType

    public var errorDescription: String? {
        switch self {
        case .moduleNotLoaded(let id): return "JS module '\(id)' is not loaded."
        case .evaluationFailed(let msg): return "JS module error: \(msg)"
        case .blockedURL(let url): return "Sandbox blocked forbidden module request to \(url)."
        case .invalidReturnType: return "JS module returned an unsupported value."
        }
    }
}

/// SSRF policy validating URLs requested by third-party JavaScript music modules.
public enum ModuleSandboxPolicy {
    internal enum HostAccessClass: Sendable, Equatable {
        /// Always denied (link-local cloud metadata, multicast, reserved/broadcast), even on private LANs.
        case alwaysBlocked
        /// Loopback, unspecified, RFC 1918, CGNAT (100.64/10), IPv6 ULA (fc00::/7), or local LAN names.
        case privateOrLocal
        /// Publicly routable host or IP.
        case publicNetwork
    }

    private static let localDomainSuffixes: [String] = [
        ".localhost",
        ".local",
        ".lan",
        ".home",
        ".home.arpa",
        ".internal",
        ".localdomain",
    ]

    public static func isAllowedURL(_ url: URL, allowPrivateLAN: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || (allowPrivateLAN && scheme == "http") else {
            return false
        }
        // Reject embedded credentials (e.g. https://user:pass@host)
        if url.user != nil || url.password != nil {
            return false
        }
        guard let rawHost = url.host, !rawHost.isEmpty else {
            return false
        }
        switch classifyHost(rawHost) {
        case .alwaysBlocked:
            return false
        case .privateOrLocal:
            return allowPrivateLAN
        case .publicNetwork:
            return true
        }
    }

    /// Returns `true` when `rawHost` is a local, loopback, or RFC 1918/4193/6598 LAN host
    /// (excluding link-local metadata/multicast/reserved addresses).
    internal static func isPrivateOrLocalHost(_ rawHost: String) -> Bool {
        classifyHost(rawHost) == .privateOrLocal
    }

    /// Classifies a hostname or IP literal (including bracketed IPv6, trailing-dot FQDNs,
    /// IPv4-mapped IPv6, and non-canonical decimal/hex/octal IPv4 spellings).
    internal static func classifyHost(_ rawHost: String) -> HostAccessClass {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return .alwaysBlocked }

        // Handle IPv6 zone identifiers (e.g. fe80::1%en0)
        if let zoneIdx = host.firstIndex(of: "%") {
            let addrPart = String(host[..<zoneIdx])
            if let ip6Class = parseAndClassifyIPv6(addrPart) {
                return ip6Class
            }
            return .alwaysBlocked
        }

        // Canonical IPv4 literal (inet_pton)
        if let ip4Class = parseAndClassifyIPv4Canonical(host) {
            return ip4Class
        }

        // Canonical IPv6 literal (inet_pton, including ::ffff:a.b.c.d IPv4-mapped)
        if let ip6Class = parseAndClassifyIPv6(host) {
            return ip6Class
        }

        // Non-canonical numeric IPv4 spellings (decimal integer 2130706433, hex 0x7f000001,
        // octal 0177.0.0.1, or 2/3-part shorthand like 127.1) via POSIX inet_aton.
        if let nonCanonical4 = parseAndClassifyIPv4NonCanonical(host) {
            return nonCanonical4
        }

        // Local hostnames & LAN suffixes
        if host == "localhost" || localDomainSuffixes.contains(where: { host.hasSuffix($0) }) {
            return .privateOrLocal
        }
        // Single-label hostnames (e.g., "nas", "mediaserver") resolve on local search domains.
        if !host.contains(".") {
            return .privateOrLocal
        }
        return .publicNetwork
    }

    /// Resolves DNS records for `url.host` and verifies every returned IPv4/IPv6 address against
    /// the same CIDR policy, blocking DNS rebinding and public-hostname-to-private-IP redirects.
    internal static func areResolvedAddressesAllowed(for url: URL, allowPrivateLAN: Bool) -> Bool {
        guard var host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            return false
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &resultPtr)
        guard status == 0, let head = resultPtr else {
            return false
        }
        defer { freeaddrinfo(head) }

        var checkedAny = false
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let current = cursor {
            let family = current.pointee.ai_family
            if family == AF_INET, let sa = current.pointee.ai_addr {
                checkedAny = true
                let ipv4 = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                if !isAccessClassAllowed(classifyIPv4(ipv4), allowPrivateLAN: allowPrivateLAN) {
                    return false
                }
            } else if family == AF_INET6, let sa = current.pointee.ai_addr {
                checkedAny = true
                let addr6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_addr
                }
                if !isAccessClassAllowed(classifyIPv6(addr6), allowPrivateLAN: allowPrivateLAN) {
                    return false
                }
            }
            cursor = current.pointee.ai_next
        }
        return checkedAny
    }

    private static func isAccessClassAllowed(_ accessClass: HostAccessClass, allowPrivateLAN: Bool) -> Bool {
        switch accessClass {
        case .alwaysBlocked: return false
        case .privateOrLocal: return allowPrivateLAN
        case .publicNetwork: return true
        }
    }

    private static func parseAndClassifyIPv4Canonical(_ host: String) -> HostAccessClass? {
        // Require strict canonical dotted-quad without leading zeros (e.g. avoid Darwin inet_pton
        // treating octal "0177.0.0.1" as decimal 177.0.0.1 instead of loopback 127.0.0.1).
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ part in
                  !part.isEmpty
                      && part.allSatisfy({ $0.isASCII && $0.isNumber })
                      && (part.count == 1 || !part.hasPrefix("0"))
              }) else {
            return nil
        }
        var addr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return classifyIPv4(UInt32(bigEndian: addr.s_addr))
    }

    private static func parseAndClassifyIPv4NonCanonical(_ host: String) -> HostAccessClass? {
        var addr = in_addr()
        guard host.withCString({ inet_aton($0, &addr) }) != 0 else {
            return nil
        }
        return classifyIPv4(UInt32(bigEndian: addr.s_addr))
    }

    private static func parseAndClassifyIPv6(_ host: String) -> HostAccessClass? {
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return nil
        }
        return classifyIPv6(addr)
    }

    private static func classifyIPv4(_ ip: UInt32) -> HostAccessClass {
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF

        // Link-local / cloud metadata (169.254.0.0/16), multicast (224.0.0.0/4), reserved/broadcast (240.0.0.0/4)
        if (b0 == 169 && b1 == 254) || b0 >= 224 {
            return .alwaysBlocked
        }
        // Unspecified (0.0.0.0/8), loopback (127.0.0.0/8), RFC 1918 (10/8, 172.16/12, 192.168/16), CGNAT (100.64/10)
        if b0 == 0 || b0 == 127 || b0 == 10 {
            return .privateOrLocal
        }
        if b0 == 172 && (16...31).contains(b1) {
            return .privateOrLocal
        }
        if b0 == 192 && b1 == 168 {
            return .privateOrLocal
        }
        if b0 == 100 && (64...127).contains(b1) {
            return .privateOrLocal
        }
        return .publicNetwork
    }

    private static func classifyIPv6(_ addr: in6_addr) -> HostAccessClass {
        let bytes: [UInt8] = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return .alwaysBlocked }

        // IPv4-mapped IPv6 (::ffff:0:0/96) -> delegate to IPv4 CIDR policy
        let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isIPv4Mapped {
            let ipv4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return classifyIPv4(ipv4)
        }

        // NAT64 well-known prefix (64:ff9b::/96) -> delegate to IPv4 CIDR policy
        let isNat64 = bytes[0] == 0x00 && bytes[1] == 0x64
            && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy { $0 == 0 }
        if isNat64 {
            let ipv4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return classifyIPv4(ipv4)
        }

        // Unspecified (::) and loopback (::1)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
            return .privateOrLocal
        }

        // Link-local (fe80::/10) and multicast (ff00::/8) -> always blocked
        if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) || bytes[0] == 0xFF {
            return .alwaysBlocked
        }

        // Unique Local Addresses (fc00::/7)
        if (bytes[0] & 0xFE) == 0xFC {
            return .privateOrLocal
        }

        return .publicNetwork
    }
}

/// Actor-isolated LRU pool of `JavaScriptCore` VMs executing open-addon JS modules safely off
/// both the main thread and Swift's cooperative concurrency thread pool.
public actor JavaScriptModuleRuntime {
    public static let shared = JavaScriptModuleRuntime()
    private static let maxLoadedModules = 12
    internal static let maxFetchBytes = 2 * 1024 * 1024
    internal static let maxSourceBytes = 2 * 1024 * 1024
    internal static let maxOutputBytes = 4 * 1024 * 1024
    internal static let maxSyncFetchesPerInvocation = 20
    private static let maxRedirects = 5

    private final class InvocationBudget: @unchecked Sendable {
        var remainingFetches: Int = JavaScriptModuleRuntime.maxSyncFetchesPerInvocation
        var deadline: Date = Date().addingTimeInterval(15)
    }

    /// Each loaded module owns its own dedicated serial worker queue so a hung module
    /// cannot deadlock unrelated modules, `isLoaded`, `unload`, or `purgeAll`.
    private final class LoadedModule: @unchecked Sendable {
        let queue: DispatchQueue
        let vm: JSVirtualMachine
        let context: JSContext
        let allowPrivateLAN: Bool
        let pristineJSONStringify: JSValue?
        let budget: InvocationBudget

        init(
            queue: DispatchQueue,
            vm: JSVirtualMachine,
            context: JSContext,
            allowPrivateLAN: Bool,
            pristineJSONStringify: JSValue?,
            budget: InvocationBudget
        ) {
            self.queue = queue
            self.vm = vm
            self.context = context
            self.allowPrivateLAN = allowPrivateLAN
            self.pristineJSONStringify = pristineJSONStringify
            self.budget = budget
        }
    }

    private struct ModuleEntry: @unchecked Sendable {
        let module: LoadedModule
        var lastUsed: Date
    }

    private final class ModuleTableBox: Sendable {
        let state = Mutex<[String: ModuleEntry]>([:])
    }

    private let moduleTable = ModuleTableBox()

    public init() {}

    public func isLoaded(moduleId: String) async -> Bool {
        moduleTable.state.withLock { $0[moduleId] != nil }
    }

    public func unload(moduleId: String) async {
        _ = moduleTable.state.withLock { $0.removeValue(forKey: moduleId) }
    }

    public func purgeAll() async {
        moduleTable.state.withLock { $0.removeAll() }
    }

    /// Loads and evaluates a JS module into its own isolated `JSVirtualMachine` + `JSContext` + serial queue.
    public func loadModule(
        moduleId: String,
        sourceCode: String,
        allowPrivateLAN: Bool = false,
        timeoutSeconds: TimeInterval = 15
    ) async throws {
        guard sourceCode.utf8.count <= Self.maxSourceBytes else {
            throw ModuleSandboxError.evaluationFailed("JS module source exceeds sandbox size limit.")
        }
        let clampedTimeout = max(0.5, min(60.0, timeoutSeconds))
        let moduleTable = self.moduleTable
        let moduleQueue = DispatchQueue(label: "com.rechord.jsmodule.\(moduleId)", qos: .userInitiated)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            let finish: @Sendable (Result<LoadedModule, Error>) -> Void = { outcome in
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    if case .success(let loaded) = outcome {
                        moduleTable.state.withLock { map in
                            while map.count >= Self.maxLoadedModules && map[moduleId] == nil {
                                guard let oldestKey = map.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else {
                                    break
                                }
                                map.removeValue(forKey: oldestKey)
                            }
                            map[moduleId] = ModuleEntry(module: loaded, lastUsed: Date())
                        }
                    }
                    return true
                }
                guard shouldResume else { return }
                switch outcome {
                case .success: continuation.resume()
                case .failure(let err): continuation.resume(throwing: err)
                }
            }
            let watchdog = Task.detached(priority: .userInitiated) {
                try? await Task.sleep(for: .seconds(clampedTimeout + 0.5))
                if !Task.isCancelled {
                    finish(.failure(ModuleSandboxError.evaluationFailed("JS module load timed out.")))
                }
            }

            moduleQueue.async {
                defer { watchdog.cancel() }
                do {
                    guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
                        throw ModuleSandboxError.evaluationFailed("Unable to allocate JavaScriptCore context.")
                    }

                    // Capture pristine JSON.stringify before evaluating untrusted module code.
                    let pristineStringify = ctx.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify")
                    let budget = InvocationBudget()
                    budget.remainingFetches = Self.maxSyncFetchesPerInvocation
                    budget.deadline = Date().addingTimeInterval(clampedTimeout)

                    var lastException: String?
                    ctx.exceptionHandler = { _, exception in
                        lastException = exception?.toString() ?? "Unknown JS exception"
                    }
                    defer { ctx.exceptionHandler = nil }

                    // Inject bounded synchronous bridge `rechordFetchSync(url)` guarded by SSRF + redirect + budget + byte-cap policy
                    let fetchBlock: @convention(block) (String) -> String = { rawURL in
                        guard budget.remainingFetches > 0 else {
                            return Self.jsonErrorPayload(status: 0, error: "Exceeded sandbox fetch limit")
                        }
                        let remainingTime = budget.deadline.timeIntervalSinceNow
                        guard remainingTime > 0.05 else {
                            return Self.jsonErrorPayload(status: 0, error: "Sandbox execution timed out")
                        }
                        budget.remainingFetches -= 1
                        guard let url = URL(string: rawURL),
                              ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: allowPrivateLAN) else {
                            return Self.jsonErrorPayload(status: 0, error: "Blocked by ReChord sandbox")
                        }
                        return Self.boundedSyncFetch(
                            url: url,
                            allowPrivateLAN: allowPrivateLAN,
                            timeoutSeconds: min(12.0, remainingTime)
                        )
                    }
                    ctx.setObject(fetchBlock, forKeyedSubscript: "rechordFetchSync" as NSString)

                    // Provide standard console no-op + lightweight module exports shim
                    ctx.evaluateScript("""
                    var exports = {};
                    var module = { exports: exports };
                    var console = { log: function(){}, warn: function(){}, error: function(){} };
                    """)

                    ctx.evaluateScript(sourceCode)
                    if let err = lastException {
                        throw ModuleSandboxError.evaluationFailed(err)
                    }

                    let loaded = LoadedModule(
                        queue: moduleQueue,
                        vm: vm,
                        context: ctx,
                        allowPrivateLAN: allowPrivateLAN,
                        pristineJSONStringify: pristineStringify,
                        budget: budget
                    )
                    finish(.success(loaded))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    /// Sendable argument bridge for passing typed values across actor boundaries into JavaScriptCore.
    public enum JSArgument: Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
        case string(String)
        case int(Int)
        case double(Double)
        case bool(Bool)
        case null

        public init(stringLiteral value: String) { self = .string(value) }
        public init(integerLiteral value: Int) { self = .int(value) }
        public init(floatLiteral value: Double) { self = .double(value) }
        public init(booleanLiteral value: Bool) { self = .bool(value) }

        var bridgeValue: Any {
            switch self {
            case .string(let s): return s
            case .int(let i): return i
            case .double(let d): return d
            case .bool(let b): return b
            case .null: return NSNull()
            }
        }
    }

    /// Invokes an exported function on a loaded JS module and returns JSON-serialized output.
    public func callExport(
        moduleId: String,
        functionName: String,
        arguments: [JSArgument] = [],
        timeoutSeconds: TimeInterval = 15
    ) async throws -> String {
        let clampedTimeout = max(0.5, min(60.0, timeoutSeconds))
        guard let loaded: LoadedModule = moduleTable.state.withLock({ map in
            guard var entry = map[moduleId] else { return nil }
            entry.lastUsed = Date()
            map[moduleId] = entry
            return entry.module
        }) else {
            throw ModuleSandboxError.moduleNotLoaded(moduleId)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let resumed = Mutex(false)
            let finish: @Sendable (Result<String, Error>) -> Void = { outcome in
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                switch outcome {
                case .success(let value): continuation.resume(returning: value)
                case .failure(let err): continuation.resume(throwing: err)
                }
            }
            let watchdog = Task.detached(priority: .userInitiated) {
                try? await Task.sleep(for: .seconds(clampedTimeout + 0.5))
                if !Task.isCancelled {
                    finish(.failure(ModuleSandboxError.evaluationFailed("JS module call timed out.")))
                }
            }

            loaded.queue.async {
                defer { watchdog.cancel() }
                do {
                    loaded.budget.remainingFetches = Self.maxSyncFetchesPerInvocation
                    loaded.budget.deadline = Date().addingTimeInterval(clampedTimeout)

                    let ctx = loaded.context
                    var lastException: String?
                    ctx.exceptionHandler = { _, exception in
                        lastException = exception?.toString() ?? "Unknown JS exception"
                    }
                    defer { ctx.exceptionHandler = nil }

                    var fn = ctx.objectForKeyedSubscript(functionName)
                    if fn == nil || fn?.isUndefined == true {
                        let mod = ctx.objectForKeyedSubscript("module")?.objectForKeyedSubscript("exports")
                        fn = mod?.objectForKeyedSubscript(functionName)
                    }
                    guard let callable = fn, !callable.isUndefined, !callable.isNull else {
                        throw ModuleSandboxError.evaluationFailed("Exported function '\(functionName)' not found.")
                    }

                    let result = callable.call(withArguments: arguments.map(\.bridgeValue))
                    if let err = lastException {
                        throw ModuleSandboxError.evaluationFailed(err)
                    }
                    guard let result, !result.isUndefined, !result.isNull else {
                        finish(.success("null"))
                        return
                    }

                    if result.isString {
                        let str = result.toString() ?? ""
                        guard str.utf8.count <= Self.maxOutputBytes else {
                            throw ModuleSandboxError.evaluationFailed("JS module output exceeds sandbox size limit.")
                        }
                        finish(.success(str))
                        return
                    }
                    let stringifyFn = loaded.pristineJSONStringify
                        ?? ctx.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify")
                    guard let stringifyFn,
                          let encoded = stringifyFn.call(withArguments: [result]) else {
                        throw ModuleSandboxError.invalidReturnType
                    }
                    if let err = lastException {
                        throw ModuleSandboxError.evaluationFailed(err)
                    }
                    guard encoded.isString, let str = encoded.toString() else {
                        throw ModuleSandboxError.invalidReturnType
                    }
                    guard str.utf8.count <= Self.maxOutputBytes else {
                        throw ModuleSandboxError.evaluationFailed("JS module output exceeds sandbox size limit.")
                    }
                    finish(.success(str))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    /// Ephemeral `URLSessionDataDelegate` enforcing per-hop redirect SSRF validation,
    /// streaming byte-limit cancellation, and mutex-guarded completion state.
    private final class SandboxFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        struct FetchState {
            var statusCode: Int = 0
            var buffer = Data()
            var redirectCount: Int = 0
            var blockedReason: String?
            var exceededLimit: Bool = false
            var signaled: Bool = false
        }

        private let allowPrivateLAN: Bool
        private let maxBytes: Int
        private let resolveDNS: Bool
        private let semaphore: DispatchSemaphore
        private let state = Mutex(FetchState())

        init(
            allowPrivateLAN: Bool,
            maxBytes: Int,
            resolveDNS: Bool,
            semaphore: DispatchSemaphore
        ) {
            self.allowPrivateLAN = allowPrivateLAN
            self.maxBytes = maxBytes
            self.resolveDNS = resolveDNS
            self.semaphore = semaphore
        }

        func snapshot() -> FetchState {
            state.withLock { $0 }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let nextURL = request.url,
                  ModuleSandboxPolicy.isAllowedURL(nextURL, allowPrivateLAN: allowPrivateLAN),
                  (!resolveDNS || ModuleSandboxPolicy.areResolvedAddressesAllowed(for: nextURL, allowPrivateLAN: allowPrivateLAN)) else {
                state.withLock { $0.blockedReason = "Blocked redirect by ReChord sandbox" }
                completionHandler(nil)
                task.cancel()
                return
            }

            let tooManyRedirects = state.withLock { st -> Bool in
                st.redirectCount += 1
                if st.redirectCount > JavaScriptModuleRuntime.maxRedirects {
                    st.blockedReason = "Too many redirects"
                    return true
                }
                return false
            }
            if tooManyRedirects {
                completionHandler(nil)
                task.cancel()
                return
            }

            let originURL = response.url ?? task.originalRequest?.url
            if let prevScheme = originURL?.scheme?.lowercased(),
               prevScheme == "https",
               nextURL.scheme?.lowercased() != "https" {
                state.withLock { $0.blockedReason = "Blocked HTTPS downgrade redirect by ReChord sandbox" }
                completionHandler(nil)
                task.cancel()
                return
            }

            // Strip sensitive headers on cross-origin redirects (scheme, host, or port change)
            var sanitized = request
            if let originURL, !WebDAVClient.sameOrigin(originURL, nextURL) {
                sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
                sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            completionHandler(sanitized)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let expectedLength = response.expectedContentLength
            let oversize = expectedLength > Int64(maxBytes)
            state.withLock { st in
                st.statusCode = status
                if oversize {
                    st.exceededLimit = true
                }
            }
            completionHandler(oversize ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let shouldCancel = state.withLock { st -> Bool in
                if st.exceededLimit || st.blockedReason != nil {
                    return true
                }
                if st.buffer.count + data.count > maxBytes {
                    st.exceededLimit = true
                    return true
                }
                st.buffer.append(data)
                return false
            }
            if shouldCancel {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let shouldSignal = state.withLock { st -> Bool in
                guard !st.signaled else { return false }
                st.signaled = true
                return true
            }
            if shouldSignal {
                semaphore.signal()
            }
        }
    }

    internal static func boundedSyncFetch(
        url: URL,
        allowPrivateLAN: Bool,
        maxBytes: Int = maxFetchBytes,
        timeoutSeconds: TimeInterval = 12,
        sessionConfiguration: URLSessionConfiguration? = nil,
        resolveDNS: Bool = true
    ) -> String {
        guard ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: allowPrivateLAN) else {
            return jsonErrorPayload(status: 0, error: "Blocked by ReChord sandbox")
        }
        if resolveDNS && !ModuleSandboxPolicy.areResolvedAddressesAllowed(for: url, allowPrivateLAN: allowPrivateLAN) {
            return jsonErrorPayload(status: 0, error: "Blocked resolved address by ReChord sandbox")
        }

        let config = sessionConfiguration ?? URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds

        let sema = DispatchSemaphore(value: 0)
        let delegate = SandboxFetchDelegate(
            allowPrivateLAN: allowPrivateLAN,
            maxBytes: maxBytes,
            resolveDNS: resolveDNS,
            semaphore: sema
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        let task = session.dataTask(with: req)
        defer {
            task.cancel()
            session.invalidateAndCancel()
        }

        task.resume()
        let waitResult = sema.wait(timeout: .now() + timeoutSeconds + 1.0)
        if waitResult == .timedOut {
            task.cancel()
            return jsonErrorPayload(status: 0, error: "Request timed out")
        }

        let snapshot = delegate.snapshot()
        if let reason = snapshot.blockedReason {
            return jsonErrorPayload(status: 0, error: reason)
        }
        if snapshot.exceededLimit {
            return jsonErrorPayload(status: snapshot.statusCode, error: "Response exceeded sandbox size limit")
        }

        let body = String(data: snapshot.buffer, encoding: .utf8) ?? ""
        let dict: [String: Any] = [
            "ok": (200...299).contains(snapshot.statusCode),
            "status": snapshot.statusCode,
            "body": body,
        ]
        if let encoded = try? JSONSerialization.data(withJSONObject: dict),
           let str = String(data: encoded, encoding: .utf8) {
            return str
        }
        return jsonErrorPayload(status: snapshot.statusCode, error: "Encoding error")
    }

    private static func jsonErrorPayload(status: Int, error: String) -> String {
        let dict: [String: Any] = [
            "ok": false,
            "status": status,
            "error": error,
            "body": "",
        ]
        if let encoded = try? JSONSerialization.data(withJSONObject: dict),
           let str = String(data: encoded, encoding: .utf8) {
            return str
        }
        return "{\"ok\":false,\"status\":0,\"body\":\"\"}"
    }
}
