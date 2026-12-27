package com.music.bitchord.playback.audio.bitperfect.usb

import com.music.bitchord.playback.audio.bitperfect.FailureKind
import dev.usbdac.DacErrorCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class UsbRetryPolicyTest {
    @Test fun codesFallIntoTheKindThatDecidesTheirRetries() {
        val expected = mapOf(
            DacErrorCode.DEVICE_LOST to UsbFailureClass.GONE,
            DacErrorCode.TRANSFER to UsbFailureClass.NOT_READY,
            DacErrorCode.CONTROL to UsbFailureClass.NOT_READY,
            DacErrorCode.BUSY to UsbFailureClass.CONTENTION,
            DacErrorCode.CLAIM to UsbFailureClass.CONTENTION,
            DacErrorCode.OPEN_FAILED to UsbFailureClass.CONTENTION,
            DacErrorCode.EXCLUSIVE_UNAVAILABLE to UsbFailureClass.CONTENTION,
            DacErrorCode.CLOCK_UNVERIFIED to UsbFailureClass.CLOCK,
            DacErrorCode.VOLUME_UNAVAILABLE to UsbFailureClass.VOLUME,
            DacErrorCode.UNSUPPORTED to UsbFailureClass.FORMAT,
            DacErrorCode.PERMISSION_DENIED to UsbFailureClass.DENIED,
        )
        for ((code, kind) in expected) assertEquals(code.name, kind, UsbFailureClass.of(code))
    }

    @Test fun theKernelsReasonOutranksTheCode() {
        assertEquals(UsbFailureClass.GONE, UsbFailureClass.of(DacErrorCode.CONTROL, "No such device (os error 19)"))
        assertEquals(UsbFailureClass.GONE, UsbFailureClass.of(DacErrorCode.CLAIM, "os error 19"))
        assertEquals(UsbFailureClass.NOT_READY, UsbFailureClass.of(DacErrorCode.OPEN_FAILED, "timed out (os error 110)"))
        // Not a longer number that starts the same way.
        assertEquals(UsbFailureClass.CONTENTION, UsbFailureClass.of(DacErrorCode.CLAIM, "os error 195"))
    }

    @Test fun ourOwnVerdictsHaveAKindToo() {
        assertEquals(UsbFailureClass.NOT_READY, UsbFailureClass.of(FailureKind.TIMEOUT))
        assertEquals(UsbFailureClass.NOT_READY, UsbFailureClass.of(FailureKind.IO))
        assertEquals(UsbFailureClass.FORMAT, UsbFailureClass.of(FailureKind.FORMAT_REJECTED))
        assertEquals(UsbFailureClass.GONE, UsbFailureClass.of(FailureKind.ROUTE_CHANGED))
    }

    @Test fun waitsGrowAndAllOfThemFitTheBudget() {
        for (kind in UsbFailureClass.entries) {
            val waits = generateSequence(0) { it + 1 }.map { UsbRetryPolicy.delayFor(kind, it) }.takeWhile { it != null }
                .map { requireNotNull(it) }.toList()
            assertEquals(waits.sorted(), waits)
            assertTrue(waits.sum() < UsbRetryPolicy.BUDGET_MS)
            val expected = when (kind) {
                UsbFailureClass.FORMAT, UsbFailureClass.DENIED -> 0
                UsbFailureClass.OTHER -> 1
                else -> 3
            }
            assertEquals(kind.name, expected, waits.size)
        }
    }
}
