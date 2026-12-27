// ReChordDSPTests — Regression tests for Objective-C NSException guard bridge.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordDSP
import Testing

@Suite("ObjCExceptionGuard")
struct ObjCExceptionGuardTests {

    @Test("Passes through return values and Swift throws on normal execution")
    func passesThroughNormalExecution() throws {
        let value = try ReChordObjCExceptionGuard.run { 42 }
        #expect(value == 42)

        struct SampleError: Error {}
        var caughtSwiftError = false
        do {
            _ = try ReChordObjCExceptionGuard.run { () throws -> Int in
                throw SampleError()
            }
        } catch is SampleError {
            caughtSwiftError = true
        }
        #expect(caughtSwiftError)
    }

    @Test("Catches Objective-C NSException cleanly as a Swift Error without crashing")
    func catchesObjectiveCNSException() {
        var caughtObjCError: ReChordObjCExceptionError?
        do {
            try ReChordObjCExceptionGuard.run {
                NSException(
                    name: .invalidArgumentException,
                    reason: "Simulated AVAudioEngine graph format mismatch"
                ).raise()
            }
        } catch let err as ReChordObjCExceptionError {
            caughtObjCError = err
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(caughtObjCError != nil)
        #expect(caughtObjCError?.name == NSExceptionName.invalidArgumentException.rawValue)
        #expect(caughtObjCError?.reason.contains("AVAudioEngine") == true)
    }
}
