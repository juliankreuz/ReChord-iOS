// ReChordDSP — Swift 6 wrapper around rechord_objc_try_block for catching AVFAudio NSExceptions.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordLoopMixC

/// Swift error bridged from a caught Objective-C `NSException`.
public struct ReChordObjCExceptionError: Error, LocalizedError, Sendable {
    public let name: String
    public let reason: String

    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }

    public var errorDescription: String? {
        reason.isEmpty ? name : "\(name): \(reason)"
    }
}

/// Converts uncatchable Objective-C `NSException`s raised by Apple audio frameworks
/// (`AVAudioEngine.connect`, `.prepare()`, `.start()`, etc.) into normal Swift `Error`s.
public enum ReChordObjCExceptionGuard {
    public static func run<T>(_ body: () throws -> T) throws -> T {
        var result: Result<T, any Error>?
        var nameBuf = [CChar](repeating: 0, count: 128)
        var reasonBuf = [CChar](repeating: 0, count: 512)
        let succeeded = rechord_objc_try_block(
            {
                result = Result { try body() }
            },
            &nameBuf,
            nameBuf.count,
            &reasonBuf,
            reasonBuf.count
        )
        if !succeeded {
            let nameBytes = nameBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let reasonBytes = reasonBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let name = String(decoding: nameBytes, as: UTF8.self)
            let reason = String(decoding: reasonBytes, as: UTF8.self)
            throw ReChordObjCExceptionError(
                name: name.isEmpty ? "NSException" : name,
                reason: reason.isEmpty ? "Objective-C exception" : reason
            )
        }
        guard let result else {
            throw ReChordObjCExceptionError(
                name: "ReChordObjCException",
                reason: "Guarded audio call returned without a result"
            )
        }
        return try result.get()
    }
}
