// ReChordNetwork — Sandboxed JavaScript module runtime powered by Apple JavaScriptCore.
// Replaces QuickJS on iOS with zero third-party C dependencies and strict SSRF URL filtering.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import JavaScriptCore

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
    public static func isAllowedURL(_ url: URL, allowPrivateLAN: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || (allowPrivateLAN && scheme == "http") else {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return allowPrivateLAN
        }
        // Always block AWS/GCP/iCloud link-local metadata endpoints (169.254.0.0/16 & fe80::)
        if host.hasPrefix("169.254.") || host.hasPrefix("fe80:") {
            return false
        }
        if !allowPrivateLAN {
            if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasSuffix(".local") {
                return false
            }
            if host.hasPrefix("172.") {
                let parts = host.split(separator: ".")
                if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                    return false
                }
            }
        }
        return true
    }
}

/// Actor-isolated LRU pool of `JavaScriptCore` VMs executing open-addon JS modules safely off the main thread.
public actor JavaScriptModuleRuntime {
    public static let shared = JavaScriptModuleRuntime()
    private static let maxLoadedModules = 12
    private static let maxFetchBytes = 2 * 1024 * 1024

    private final class LoadedModule: @unchecked Sendable {
        let vm: JSVirtualMachine
        let context: JSContext
        let allowPrivateLAN: Bool
        var lastUsed: Date

        init(vm: JSVirtualMachine, context: JSContext, allowPrivateLAN: Bool) {
            self.vm = vm
            self.context = context
            self.allowPrivateLAN = allowPrivateLAN
            self.lastUsed = Date()
        }
    }

    private var modules: [String: LoadedModule] = [:]

    public init() {}

    public func isLoaded(moduleId: String) -> Bool {
        modules[moduleId] != nil
    }

    public func unload(moduleId: String) {
        modules.removeValue(forKey: moduleId)
    }

    public func purgeAll() {
        modules.removeAll()
    }

    /// Loads and evaluates a JS module into its own isolated `JSVirtualMachine` + `JSContext`.
    public func loadModule(moduleId: String, sourceCode: String, allowPrivateLAN: Bool = false) throws {
        evictIfNeeded()

        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
            throw ModuleSandboxError.evaluationFailed("Unable to allocate JavaScriptCore context.")
        }

        var lastException: String?
        ctx.exceptionHandler = { _, exception in
            lastException = exception?.toString() ?? "Unknown JS exception"
        }
        defer { ctx.exceptionHandler = nil }

        // Inject bounded synchronous bridge `rechordFetchSync(url)` guarded by SSRF policy
        let fetchBlock: @convention(block) (String) -> String = { rawURL in
            guard let url = URL(string: rawURL),
                  ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: allowPrivateLAN) else {
                return "{\"ok\":false,\"status\":0,\"error\":\"Blocked by ReChord sandbox\"}"
            }
            return Self.boundedSyncFetch(url: url)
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

        modules[moduleId] = LoadedModule(vm: vm, context: ctx, allowPrivateLAN: allowPrivateLAN)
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
    public func callExport(moduleId: String, functionName: String, arguments: [JSArgument] = []) throws -> String {
        guard let loaded = modules[moduleId] else {
            throw ModuleSandboxError.moduleNotLoaded(moduleId)
        }
        loaded.lastUsed = Date()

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
            return "null"
        }

        if result.isString {
            return result.toString() ?? ""
        }
        if let jsonStringify = ctx.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify"),
           let encoded = jsonStringify.call(withArguments: [result]),
           let str = encoded.toString() {
            return str
        }
        throw ModuleSandboxError.invalidReturnType
    }

    private func evictIfNeeded() {
        while modules.count >= Self.maxLoadedModules {
            guard let oldestKey = modules.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else {
                break
            }
            modules.removeValue(forKey: oldestKey)
        }
    }

    private static func boundedSyncFetch(url: URL) -> String {
        final class FetchBox: @unchecked Sendable {
            var payload = "{\"ok\":false,\"status\":0,\"body\":\"\"}"
        }
        let box = FetchBox()
        let sema = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let task = URLSession.shared.dataTask(with: req) { data, response, _ in
            defer { sema.signal() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let bounded = data.map { Data($0.prefix(Self.maxFetchBytes)) } ?? Data()
            let body = String(data: bounded, encoding: .utf8) ?? ""
            let dict: [String: Any] = [
                "ok": (200...299).contains(status),
                "status": status,
                "body": body,
            ]
            if let encoded = try? JSONSerialization.data(withJSONObject: dict),
               let str = String(data: encoded, encoding: .utf8) {
                box.payload = str
            }
        }
        task.resume()
        _ = sema.wait(timeout: .now() + 13)
        return box.payload
    }
}
