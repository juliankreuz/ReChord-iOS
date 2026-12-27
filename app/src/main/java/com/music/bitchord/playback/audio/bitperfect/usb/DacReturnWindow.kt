package com.music.bitchord.playback.audio.bitperfect.usb

/**
 * A DAC that drops off USB while it plays is often back a moment later: a loose cable, or a DAC
 * that restarts itself. For [WINDOW_MS] the stream waits for it in silence instead of pausing.
 * The DAC that returns has a new device id, so it is recognised by its vendor and product id.
 *
 * Pure: the owner reports what is attached to [look] and acts on the state it answers.
 */
internal class DacReturnWindow(private val clock: () -> Long) {
    enum class State {
        /** No DAC is waited for. */
        IDLE,

        /** The DAC is gone, not allowed yet, or has only just come back. */
        WAITING,

        /** The DAC is back and may be opened. */
        RETURNED,

        /** It did not come back in time; kept until [close] so the stream that waited can end. */
        EXPIRED,
    }

    @Volatile
    var state = State.IDLE
        private set

    /** The id the DAC had when it left. */
    var deviceId = 0
        private set
    private var model = ""
    private var startedAtMs = 0L
    private var presentSinceMs: Long? = null

    /** Whether the stream is still waiting for the DAC, or for its claim. */
    val open: Boolean get() = state == State.WAITING || state == State.RETURNED

    val waitedMs: Long get() = clock() - startedAtMs

    /** Whether the wait is for the DAC that had this [deviceId]. */
    fun isFor(deviceId: Int): Boolean = open && this.deviceId == deviceId

    /** The DAC [deviceId] has gone. Hearing of the same departure twice does not extend the wait. */
    fun begin(deviceId: Int, model: String) {
        presentSinceMs = null
        if (!isFor(deviceId)) {
            this.deviceId = deviceId
            this.model = model
            startedAtMs = clock()
        }
        state = State.WAITING
    }

    /** What is attached now: the [model] of the DAC, null without one, and whether it is [permitted]. */
    fun look(model: String?, permitted: Boolean): State {
        if (!open) return state
        val now = clock()
        val usable = model == this.model && permitted
        if (!usable) {
            presentSinceMs = null
            state = State.WAITING
        } else if (state == State.WAITING) {
            val since = presentSinceMs ?: now.also { presentSinceMs = it }
            if (now - since >= SETTLE_MS) state = State.RETURNED
        }
        // A DAC seen in time gets its settle, even when that ends just after the window.
        if (state == State.WAITING && now - startedAtMs >= WINDOW_MS && presentSinceMs == null) state = State.EXPIRED
        return state
    }

    /** Gives up before the window ends. */
    fun expire() {
        state = State.EXPIRED
    }

    /** Ends the wait, whatever came of it. */
    fun close() {
        state = State.IDLE
        presentSinceMs = null
    }

    companion object {
        const val WINDOW_MS = 3_000L

        /** A DAC that drops keeps being listed for a moment, and one that returns needs a moment. */
        const val SETTLE_MS = 500L

        /** Nothing waits longer than this, even when no stream comes back for a DAC that returned. */
        const val LIMIT_MS = 8_000L
    }
}
