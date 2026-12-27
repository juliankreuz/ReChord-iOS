package com.music.bitchord.playback.audio.bitperfect.route

import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver
import com.music.bitchord.playback.audio.bitperfect.BitPerfectTransportException
import com.music.bitchord.playback.audio.bitperfect.FailureKind
import com.music.bitchord.playback.audio.bitperfect.usb.UsbFailureClass
import com.music.bitchord.playback.audio.bitperfect.usb.UsbRetryPolicy
import com.music.bitchord.playback.audio.bitperfect.usb.UsbdacDirectTransport

/**
 * The recovery ladder for one sink: walks a [RoutePlan], remembers what failed,
 * and never tries a failed candidate twice within a stream, even after its
 * [RouteMemory] entry has expired. Direct USB first gets the fresh claims
 * [UsbRetryPolicy] allows for its kind of failure. The proof that a candidate works is the
 * transport's own progress watchdog; its verdict arrives at [recordFailure].
 */
internal class OutputSupervisor(private val memory: RouteMemory) {
    private val failed = HashSet<RouteCandidate>()
    private var plan: RoutePlan? = null
    private var current: RouteCandidate? = null
    private var routeLosses = 0
    private var disconnectLosses = 0

    /** Fresh claims Direct USB has used since it last played steadily, per candidate. */
    private val attempts = HashMap<RouteCandidate, Int>()
    private var streamRetries = 0

    /**
     * What earlier plans of this stream offered. While Direct USB is claimed again
     * Android may not list the DAC, so the plan of a retry can lack its Android outputs.
     */
    private val offeredBefore = LinkedHashSet<RouteCandidate>()
    private var playedSteadily = false

    /** The Direct USB candidate the next open tries again; null while nothing is being retried. */
    private var pendingRetry: RouteCandidate? = null

    /** How long the next open waits while [retrying]. */
    @Volatile var retryDelayMs = 0L
        private set

    /**
     * Set when the next open tries Direct USB again on the same DAC: it needs
     * only a short settle, not Android taking the DAC back. Cleared once that
     * open has an answer.
     */
    @Volatile var retrying = false
        private set

    /** The highest-priority output that was passed over, if any. */
    @Volatile var note: RouteSkip? = null
        private set

    @Synchronized
    fun newStream() {
        failed.clear()
        attempts.clear()
        streamRetries = 0
        offeredBefore.clear()
        playedSteadily = false
        clearRetry()
        routeLosses = 0
        disconnectLosses = 0
        plan = null
        current = null
        note = null
        memory.newStream()
    }

    /** The output has played steadily: what went wrong before no longer counts against it. */
    @Synchronized
    fun notePlayedSteadily() {
        val candidate = current ?: return
        attempts.remove(candidate)
        playedSteadily = true
        if (candidate.driver == BitPerfectDriver.USB_DIRECT) {
            disconnectLosses = 0
            memory.noteDirectUsbPlayed()
        }
    }

    /**
     * The time for recovery ran out while Direct USB was still being retried: it
     * has failed this stream, whatever the next claim would have said.
     */
    @Synchronized
    fun giveUpRetrying() {
        val candidate = pendingRetry ?: return
        clearRetry()
        condemn(candidate, FailureKind.IO)
        note = note ?: skipOf(candidate, RouteMemory.reasonFor(FailureKind.IO))
    }

    /** Claims one more try of Direct USB for this [failure], when [UsbRetryPolicy] grants it. */
    private fun takeRetry(candidate: RouteCandidate, failure: UsbFailureClass): Boolean {
        if (candidate.driver != BitPerfectDriver.USB_DIRECT) return false
        // An output already held back gets its single try and nothing more.
        if (plan?.ignoredTransient == true && !playedSteadily) return false
        if (streamRetries >= UsbRetryPolicy.MAX_PER_STREAM) return false
        val used = attempts[candidate] ?: 0
        val delay = UsbRetryPolicy.delayFor(failure, used) ?: return false
        attempts[candidate] = used + 1
        streamRetries++
        retryDelayMs = delay
        pendingRetry = candidate
        retrying = true
        return true
    }

    private fun clearRetry() {
        retrying = false
        retryDelayMs = 0L
        pendingRetry = null
    }

    private fun condemn(candidate: RouteCandidate, kind: FailureKind) {
        failed += candidate
        memory.record(candidate, kind)
    }

    /** How many times the open candidate has been claimed again, for the log. */
    val retriesUsed: Int @Synchronized get() = streamRetries

    /**
     * Opens the first candidate that will, or throws the first reason none did.
     * A failure that took the DAC ends the call at once: it is thrown still
     * marked [BitPerfectTransportException.awaitsHandback] when candidates
     * remain, for the caller to ask again once Android has the DAC back.
     */
    fun <T> open(plan: RoutePlan, factory: (RouteCandidate) -> T): T {
        synchronized(this) {
            if (retrying) this.plan?.let { offeredBefore += it.candidates }
            this.plan = plan
            current = null
        }
        val passedOver = mutableListOf<RouteSkip>()
        var firstError: BitPerfectTransportException? = null
        for (step in plan.steps) {
            when (step) {
                is RouteStep.Skip -> passedOver += step.skip
                is RouteStep.Try -> {
                    val candidate = step.candidate
                    val alreadyFailed = synchronized(this) {
                        if (candidate in failed) {
                            skipOf(candidate, memory.blocked(candidate) ?: SkipReason.FAILED)
                        } else {
                            null
                        }
                    }
                    if (alreadyFailed != null) {
                        passedOver += alreadyFailed
                        continue
                    }
                    try {
                        val opened = factory(candidate)
                        synchronized(this) {
                            memory.forget(candidate)
                            clearRetry()
                            current = candidate
                            note = passedOver.firstOrNull { !it.isAnsweredBy(candidate) }
                        }
                        return opened
                    } catch (error: BitPerfectTransportException) {
                        val rethrow = synchronized(this) {
                            if (error.retrySame) {
                                // A parked DAC that could not move is claimed afresh: that is its retry.
                                if (error.message != UsbdacDirectTransport.RETUNE_FAILED ||
                                    !takeRetry(candidate, UsbFailureClass.NOT_READY)
                                ) {
                                    // Waiting for our own release is not a try: only its own short wait applies.
                                    retryDelayMs = 0L
                                    if (candidate.driver == BitPerfectDriver.USB_DIRECT) pendingRetry = candidate
                                }
                                error
                            } else if (error.usbFailure?.let { takeRetry(candidate, it) } == true) {
                                // The DAC is claimed afresh after a wait that suits the failure.
                                BitPerfectTransportException(
                                    error.message.orEmpty(),
                                    error,
                                    error.kind,
                                    awaitsHandback = true,
                                    retrySame = true,
                                    usbFailure = error.usbFailure,
                                )
                            } else {
                                clearRetry()
                                condemn(candidate, error.kind)
                                passedOver += skipOf(candidate, RouteMemory.reasonFor(error.kind))
                                if (error.awaitsHandback) {
                                    note = passedOver.first()
                                    if (hasRemaining(plan)) {
                                        error
                                    } else {
                                        BitPerfectTransportException(error.message.orEmpty(), error, error.kind)
                                    }
                                } else {
                                    firstError = firstError ?: error
                                    null
                                }
                            }
                        }
                        if (rethrow != null) throw rethrow
                    }
                }
            }
        }
        synchronized(this) {
            note = passedOver.firstOrNull()
        }
        throw firstError ?: BitPerfectTransportException("format", kind = FailureKind.FORMAT_REJECTED)
    }

    /**
     * Condemns the open candidate, or with [mayRetry] lets Direct USB try again
     * first ([retrying]) as far as [UsbRetryPolicy] allows for [usbFailure]. True when the plan still holds another to try.
     *
     * On a physical disconnect ([disconnected]) with [mayRetry], Direct USB may return
     * [MAX_DIRECT_RETURNS] times before it plays steadily again; an Android output is
     * forgiven one reconnect. When [mayRetry] is false, stop immediately without probing
     * stale pre-unplug candidates so playback pauses cleanly.
     */
    @Synchronized
    fun recordFailure(
        kind: FailureKind,
        mayRetry: Boolean = false,
        disconnected: Boolean = false,
        usbFailure: UsbFailureClass? = null,
    ): Boolean {
        val candidate = current ?: return false
        current = null
        if (kind == FailureKind.ROUTE_CHANGED) {
            if (disconnected) {
                val direct = candidate.driver == BitPerfectDriver.USB_DIRECT
                val limit = if (direct) MAX_DIRECT_RETURNS else MAX_DISCONNECT_ROUTE_LOSSES
                if (mayRetry && disconnectLosses < limit && (!direct || streamRetries < UsbRetryPolicy.MAX_PER_STREAM)) {
                    if (direct) streamRetries++
                    disconnectLosses++
                    return true
                }
                condemn(candidate, kind)
                note = note ?: skipOf(candidate, RouteMemory.reasonFor(kind))
                return false
            }
            if (routeLosses < MAX_ROUTE_LOSSES) {
                // The output went away (a DAC re-enumerating); it did not misbehave, so
                // it is neither condemned for this stream nor blocked for 30 seconds.
                routeLosses++
                return true
            }
        }
        // A lost route was answered above, and a rejected rate stays rejected.
        if (mayRetry && kind != FailureKind.ROUTE_CHANGED && kind != FailureKind.FORMAT_REJECTED &&
            takeRetry(candidate, usbFailure ?: UsbFailureClass.of(kind))
        ) {
            return true
        }
        condemn(candidate, kind)
        note = note ?: skipOf(candidate, RouteMemory.reasonFor(kind))
        return plan?.let(::hasRemaining) == true
    }

    private companion object {
        /** Route losses forgiven per stream; a route that keeps vanishing is a fault. */
        const val MAX_ROUTE_LOSSES = 2
        /** Physical disconnect losses forgiven per stream while the DAC is still attached. */
        const val MAX_DISCONNECT_ROUTE_LOSSES = 1
        /** How often in a row Direct USB waits for a DAC that dropped off USB; see DacReturnWindow. */
        const val MAX_DIRECT_RETURNS = 3
    }

    private fun hasRemaining(plan: RoutePlan) =
        (plan.candidates + offeredBefore).any { it !in failed && memory.blocked(it, plan.ignoredTransient) == null }

    private fun RouteSkip.isAnsweredBy(candidate: RouteCandidate) =
        candidate.convert && driver == candidate.driver && reason == SkipReason.UNSUPPORTED

    private fun skipOf(candidate: RouteCandidate, reason: SkipReason) = RouteSkip(
        candidate.driver, reason, candidate.bits.takeIf { candidate.driver == BitPerfectDriver.DIRECT_PCM },
    )
}
