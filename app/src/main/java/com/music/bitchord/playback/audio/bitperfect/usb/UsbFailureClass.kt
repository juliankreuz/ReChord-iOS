/*
 * Copyright (C) 2026 ReChord Project
 *
 * Licensed under the GNU General Public License v3.0 (GPL-3.0).
 */
package com.music.bitchord.playback.audio.bitperfect.usb

import com.music.bitchord.playback.audio.bitperfect.FailureKind
import dev.usbdac.DacErrorCode

/**
 * What kind of trouble a Direct USB failure is, which decides whether trying the
 * same DAC again can help. It describes the failure, never a vendor or model.
 */
internal enum class UsbFailureClass {
    /** The DAC left the bus, or is re-enumerating after a rate change. */
    GONE,

    /** The DAC is there but did not answer in time. */
    NOT_READY,

    /** Something still holds the DAC, or it could not be claimed yet. */
    CONTENTION,

    /** The DAC's clock could not be confirmed. */
    CLOCK,

    /** The DAC has a volume control that could not be reached this time. */
    VOLUME,

    /** The DAC does not offer the format. */
    FORMAT,

    /** Only the listener can change the answer: permission, or a fixed volume to approve. */
    DENIED,

    OTHER,
    ;

    companion object {
        /** [detail] is read because the kernel's own reason can be more exact than [code]. */
        fun of(code: DacErrorCode, detail: String = ""): UsbFailureClass = when {
            code == DacErrorCode.DEVICE_LOST || GONE_DETAIL.containsMatchIn(detail) -> GONE
            TIMED_OUT_DETAIL.containsMatchIn(detail) -> NOT_READY
            else -> when (code) {
                DacErrorCode.TRANSFER,
                DacErrorCode.CONTROL,
                DacErrorCode.RECONFIGURE_DRAIN_TIMEOUT,
                -> NOT_READY
                DacErrorCode.BUSY,
                DacErrorCode.CLAIM,
                DacErrorCode.OPEN_FAILED,
                DacErrorCode.EXCLUSIVE_UNAVAILABLE,
                -> CONTENTION
                DacErrorCode.CLOCK_UNVERIFIED -> CLOCK
                DacErrorCode.VOLUME_UNAVAILABLE -> VOLUME
                DacErrorCode.UNSUPPORTED,
                DacErrorCode.IMPLICIT_FEEDBACK_UNSUPPORTED,
                DacErrorCode.INVALID_ARGUMENT,
                DacErrorCode.CONFIGURATION_UNAVAILABLE,
                DacErrorCode.CONFIGURATION_SELECTION_FAILED,
                DacErrorCode.PLATFORM_UNSUPPORTED,
                -> FORMAT
                DacErrorCode.PERMISSION_DENIED -> DENIED
                else -> OTHER
            }
        }

        /** For a failure that carries no usbdac code, such as one found by our own watchdog. */
        fun of(kind: FailureKind): UsbFailureClass = when (kind) {
            FailureKind.FORMAT_REJECTED -> FORMAT
            FailureKind.ROUTE_CHANGED -> GONE
            FailureKind.IO, FailureKind.TIMEOUT -> NOT_READY
            FailureKind.PROTOCOL -> OTHER
        }

        private val GONE_DETAIL = Regex("""no such device|os error 19\b""", RegexOption.IGNORE_CASE)
        private val TIMED_OUT_DETAIL = Regex("""os error 110\b""", RegexOption.IGNORE_CASE)
    }
}

/**
 * How often, and after how long, Direct USB is tried again on the same DAC before
 * the stream moves on. The waits grow because a DAC that needs longer than the
 * first one is usually still settling after a rate change.
 */
internal object UsbRetryPolicy {
    /**
     * The whole recovery, from the first fault to giving up. With the wait for
     * Android to take the DAC back it stays within Media3's 10 s limit for a
     * player that is playing without progress.
     */
    const val BUDGET_MS = 7_000L

    /** Fresh claims allowed in one stream, so a DAC that keeps dropping out ends on Android's output. */
    const val MAX_PER_STREAM = 8

    private val BACKOFF_MS = longArrayOf(500L, 1_000L, 2_000L)

    /** The wait before retry number [attempt] (from 0), or null when trying again cannot help. */
    fun delayFor(failure: UsbFailureClass, attempt: Int): Long? = when (failure) {
        UsbFailureClass.FORMAT, UsbFailureClass.DENIED -> null
        UsbFailureClass.OTHER -> BACKOFF_MS[0].takeIf { attempt == 0 }
        UsbFailureClass.GONE,
        UsbFailureClass.NOT_READY,
        UsbFailureClass.CONTENTION,
        UsbFailureClass.CLOCK,
        UsbFailureClass.VOLUME,
        -> BACKOFF_MS.getOrNull(attempt)
    }
}
