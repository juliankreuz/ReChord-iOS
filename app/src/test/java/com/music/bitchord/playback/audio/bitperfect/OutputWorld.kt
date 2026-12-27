package com.music.bitchord.playback.audio.bitperfect

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.audio.AudioSink
import com.music.bitchord.data.settings.BitPerfectMode
import com.music.bitchord.data.settings.WiredHiResDriver
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver.DIRECT_PCM
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver.USB_DIRECT
import com.music.bitchord.playback.audio.bitperfect.route.AndroidUsbSnapshot
import com.music.bitchord.playback.audio.bitperfect.route.AndroidWarmup
import com.music.bitchord.playback.audio.bitperfect.route.DeviceSnapshot
import com.music.bitchord.playback.audio.bitperfect.route.MixerAnswerRetry
import com.music.bitchord.playback.audio.bitperfect.route.OutputRoutePlanner
import com.music.bitchord.playback.audio.bitperfect.route.OutputSupervisor
import com.music.bitchord.playback.audio.bitperfect.route.RouteMemory
import com.music.bitchord.playback.audio.bitperfect.route.RoutingInputs
import com.music.bitchord.playback.audio.bitperfect.route.SettingsSnapshot
import com.music.bitchord.playback.audio.bitperfect.route.StreamFormat
import com.music.bitchord.playback.audio.bitperfect.route.UsbArrival
import com.music.bitchord.playback.audio.bitperfect.route.UsbDirectSnapshot
import com.music.bitchord.playback.audio.bitperfect.usb.DacReturnWindow
import com.music.bitchord.playback.audio.bitperfect.usb.UsbRetryPolicy
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** [BitPerfectOutput] without Android: the planner, supervisor and memory are the real ones. */
internal class OutputWorld(var mode: BitPerfectMode, var sdk: Int = 34) : BitPerfectOutputs {
    var now = 0L
    val memory = RouteMemory { now }
    private val supervisor = OutputSupervisor(memory)
    val handback = UsbHandback { now }
    var androidListed = true

    /** Android lists the DAC before it offers its mixer profiles and direct depths. */
    var androidOffered = true

    /** When the DAC was plugged in, null for a DAC that was already there. */
    var attachedAtMs: Long? = null

    /** The DAC is physically attached, whether or not Android lists it. */
    var usbPresent = true

    /** Android offers its bit-perfect mixer; without it only Direct PCM is left on Android's side. */
    var mixerOffered = true

    /** How often Direct PCM at a rate is still answered with Android's mixer. */
    val mixerAnswers = mutableMapOf<Int, Int>()

    /** The rates Android lists for the DAC; null when it lists none. */
    var ratesListed: Set<Int>? = null
    val arrival = UsbArrival()
    private val mixerRetry = MixerAnswerRetry(arrival)
    private var ownReleaseAtMs: Long? = null

    /** Direct USB dropping off and returning, as [BitPerfectOutput] waits for it. */
    val returning = DacReturnWindow { now }
    var usbDeviceId = 5
    var listenerPaused = false

    /** How often playback was paused because the DAC is gone. */
    var pauses = 0
    private var lastPausedFor: Int? = null
    private var pollAt = 0L
    var permission = true
    var revision = 0
    val refuse = mutableMapOf<BitPerfectDriver, FailureKind>()
    /** When true, a Direct USB refusal skips handback (simulating a pre-claim wake error). */
    var refuseWithoutClaim = false
    var refuseRate: Int? = null
    val attempts = mutableListOf<BitPerfectDriver>()
    val opened = mutableListOf<BitPerfectAudioSinkTest.FakeTransport>()
    val recovered = mutableListOf<TransportFailure>()
    private var openedMode: BitPerfectMode? = null
    private var openedRevision = 0
    private var policyReopenDirect = false
    private var retryAt = 0L

    fun plan(rate: Int, channels: Int, bits: Int, ignoreTransient: Boolean = false) = OutputRoutePlanner.plan(
        RoutingInputs(
            SettingsSnapshot(mode, WiredHiResDriver.AUTO, convert = false),
            DeviceSnapshot(
                sdkInt = sdk,
                usbDirect = UsbDirectSnapshot("/dev/usb/$usbDeviceId", permission, true, UsbVolumeMode.HARDWARE)
                    .takeIf { usbPresent },
                androidUsb = AndroidUsbSnapshot(
                    "android:7", mixerExact = androidOffered && mixerOffered,
                    directDepths = if (androidOffered) mapOf(rate to setOf(16, 24, 32)) else emptyMap(),
                ).takeIf { androidListed },
            ),
            StreamFormat(rate, channels, bits),
        ),
    ) { memory.blocked(it, ignoreTransient) }

    /** As [BitPerfectOutput.plan]: when everything is held back for a while, the best gets its try. */
    private fun planned(rate: Int, channels: Int, bits: Int) =
        plan(rate, channels, bits).takeIf { it.candidates.isNotEmpty() }
            ?: plan(rate, channels, bits, ignoreTransient = true)

    /** As [BitPerfectOutput]: an empty plan just after a release or a plug is not yet an answer. */
    private fun warming(plan: com.music.bitchord.playback.audio.bitperfect.route.RoutePlan) = AndroidWarmup.waits(
        plan.mode, usbPresent, plan.candidates.isNotEmpty(),
        AndroidWarmup.sinceChange(handback.sinceReleaseMs, attachedAtMs?.let { now - it }),
    )

    private fun waitingForDac(): Boolean {
        if (!returning.open) return false
        if (listenerPaused) returning.close() else {
            if (returning.look(DAC.takeIf { usbPresent }, permission) == DacReturnWindow.State.EXPIRED) pauseForDac()
        }
        return returning.state == DacReturnWindow.State.WAITING
    }

    private fun pauseForDac() {
        returning.expire()
        if (lastPausedFor == returning.deviceId) return
        lastPausedFor = returning.deviceId
        pauses++
    }

    /** The DAC drops off USB; the stream hears of it by itself. */
    fun dropDac(stillListed: Boolean = false) {
        usbPresent = stillListed
        opened.last().fault = TransportFailure(FailureKind.ROUTE_CHANGED, "USB DAC disconnected", disconnected = true)
    }

    /** The DAC is back, as a new device. */
    fun returnDac() {
        usbPresent = true
        usbDeviceId++
    }

    override fun canOpen(sampleRate: Int, channels: Int, sourceBits: Int, requester: Any): Boolean {
        if (waitingForDac()) return true
        val plan = planned(sampleRate, channels, sourceBits)
        return plan.candidates.isNotEmpty() || normalOutputPending() || warming(plan)
    }

    override fun open(sampleRate: Int, channels: Int, sourceBits: Int, requester: Any): BitPerfectTransport {
        if (waitingForDac()) {
            throw BitPerfectTransportException(
                "usb_detached", kind = FailureKind.ROUTE_CHANGED, awaitsHandback = true, retrySame = true,
            )
        }
        if (returning.state == DacReturnWindow.State.EXPIRED) {
            returning.close()
            throw BitPerfectTransportException("no_usb", kind = FailureKind.ROUTE_CHANGED)
        }
        policyReopenDirect = false
        val plan = planned(sampleRate, channels, sourceBits)
        val warming = warming(plan)
        return try {
            openPlan(plan, sampleRate, channels)
        } catch (error: BitPerfectTransportException) {
            if (!error.awaitsHandback && warming) {
                pollAt = now + AndroidWarmup.POLL_MS
                throw BitPerfectTransportException(error.message.orEmpty(), error, error.kind, awaitsHandback = true)
            }
            if (!error.awaitsHandback &&
                (plan.mode == BitPerfectMode.USB_DIRECT || plan.mode == BitPerfectMode.USB_ANDROID) &&
                normalOutputPending()
            ) {
                throw BitPerfectTransportException(error.message.orEmpty(), error, error.kind, awaitsHandback = true)
            }
            throw error
        }
    }

    private fun openPlan(
        plan: com.music.bitchord.playback.audio.bitperfect.route.RoutePlan,
        sampleRate: Int,
        channels: Int,
    ): BitPerfectTransport {
        return supervisor.open(plan) { candidate ->
            attempts += candidate.driver
            val claimed = candidate.driver == USB_DIRECT
            if (candidate.driver == DIRECT_PCM) answerWithMixer(sampleRate)
            val kind = refuse[candidate.driver] ?: FailureKind.FORMAT_REJECTED.takeIf { refuseRate == sampleRate }
            if (kind != null) {
                val didClaim = claimed && !refuseWithoutClaim
                if (didClaim) {
                    androidListed = false
                    handback.start(UsbHandback.FAILED_CLAIM_SETTLE_MS)
                }
                throw BitPerfectTransportException("refused", kind = kind, awaitsHandback = didClaim)
            }
            if (claimed) androidListed = false
            mixerRetry.reset()
            if (returning.open) returning.close()
            lastPausedFor = null
            openedMode = mode
            openedRevision = revision
            BitPerfectAudioSinkTest.FakeTransport(sampleRate, channels, 16, driver = candidate.driver)
                .also(opened::add)
        }
    }

    /** As [BitPerfectOutput.open]: Android's mixer instead of the exact output, asked for again or taken. */
    private fun answerWithMixer(rate: Int) {
        val left = mixerAnswers[rate] ?: 0
        if (left == 0) {
            mixerRetry.opened(rate)
            return
        }
        mixerAnswers[rate] = left - 1
        val since = listOfNotNull(
            AndroidWarmup.sinceChange(handback.sinceReleaseMs, attachedAtMs?.let { now - it }),
            ownReleaseAtMs?.let { now - it },
        ).minOrNull()
        val delay = mixerRetry.next(rate, since, rateListed = ratesListed?.contains(rate) != false)
        if (delay != null) pollAt = now + delay
        throw BitPerfectTransportException(
            BitPerfectOutput.DIRECT_ROUTED_TO_MIXER, kind = FailureKind.IO,
            awaitsHandback = delay != null, retrySame = delay != null,
        )
    }

    override fun noteNormalOutputStopped() {
        ownReleaseAtMs = now
    }

    override fun newStream() {
        mixerRetry.reset()
        if (returning.state == DacReturnWindow.State.EXPIRED) returning.close()
        pollAt = 0L
        supervisor.newStream()
    }

    /** As [BitPerfectOutput] decides it for a Direct USB stream. */
    override fun policyChange(transport: BitPerfectTransport): String? = when {
        transport.driver != USB_DIRECT -> null
        mode != BitPerfectMode.USB_DIRECT -> "mode now ${mode.name}"
        revision != openedRevision -> "usb settings changed"
        else -> null
    }

    override fun isPolicyCurrent(transport: BitPerfectTransport) = policyChange(transport) == null

    override fun recover(transport: BitPerfectTransport, reason: TransportFailure, requester: Any): Boolean {
        recovered += reason
        if (reason.policy) {
            policyReopenDirect = mode == BitPerfectMode.USB_DIRECT
            if (policyReopenDirect) retryAt = now + UsbHandback.FAILED_CLAIM_SETTLE_MS
            return true
        }
        if (reason.disconnected && transport.driver == USB_DIRECT) {
            val waits = !listenerPaused
            if (waits) returning.begin(usbDeviceId, DAC)
            val more = supervisor.recordFailure(reason.kind, mayRetry = waits, disconnected = true)
            if (!more && waits) pauseForDac()
            return more
        }
        return supervisor.recordFailure(reason.kind, mayRetry = false)
    }

    override fun reopenPending() = when {
        waitingForDac() -> true
        returning.open -> false
        now < pollAt -> true
        supervisor.retrying || policyReopenDirect -> now < retryAt
        else -> normalOutputPending()
    }

    override fun failoverLimitMs() =
        if (returning.open) UsbRetryPolicy.BUDGET_MS else BitPerfectAudioSink.FAILOVER_LIMIT_MS

    override fun onFailoverTimeout(sampleRate: Int, channels: Int, sourceBits: Int, requester: Any) {
        if (returning.open) pauseForDac()
    }

    override fun retriesDirectUsb() = returning.open

    override fun release(requester: Any) {
        if (opened.lastOrNull()?.driver == USB_DIRECT) handback.start() else ownReleaseAtMs = now
    }

    override fun publish(status: BitPerfectOutput.Status, requester: Any) = Unit
    override fun publishIdle(requester: Any) = Unit
    override fun normalOutputPending() = handback.pending { androidListed }

    private companion object {
        const val DAC = "20b1:3008"
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class WorldPlayback(val world: OutputWorld, private val rate: Int = 48_000) {
    val normal = BitPerfectAudioSinkTest.RecordingSink()
    val router = BitPerfectRoutingSink(normal, BitPerfectAudioSink(world) { world.now })
    private val input: ByteBuffer = ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN).apply {
        repeat(12) { putShort(it.toShort()) }
        flip()
    }

    fun start(rate: Int = this.rate) {
        configure(rate)
        router.play()
    }

    /** A track of [rate] is next; the one playing drains first. */
    fun configure(rate: Int) {
        router.configure(
            AudioSink.AudioSinkConfig.Builder(
                Format.Builder().setSampleMimeType(MimeTypes.AUDIO_RAW).setPcmEncoding(C.ENCODING_PCM_16BIT)
                    .setSampleRate(rate).setChannelCount(2).build(),
            ).build(),
        )
    }

    /** Everything written to the open output has been heard. */
    fun hear() {
        world.opened.last().advance(Long.MAX_VALUE / 2)
        tick()
    }

    fun offer() = router.handleBuffer(input, 0, 1)

    /** The next decoded buffer of the track, after what was heard has been retired. */
    fun offerNext() = router.handleBuffer(
        ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN).apply {
            repeat(12) { putShort(it.toShort()) }
            flip()
        },
        0, 1,
    )

    fun tick() = router.getCurrentPositionUs(false)

    fun pump(times: Int = 3, step: Long = UsbHandback.FAILED_CLAIM_SETTLE_MS + 1) {
        repeat(times) {
            world.now += step
            tick()
        }
    }

    val allSamples = (0..11).map(Int::toShort)
}
