package com.opencapture.opencine.decoder

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import com.opencapture.opencine.media.CodecFailureAction
import com.opencapture.opencine.media.CodecFailurePolicy
import com.opencapture.opencine.media.DecoderErrorLifetime
import com.opencapture.opencine.media.DecoderErrorCall
import com.opencapture.opencine.media.DecoderErrorOrigin
import com.opencapture.opencine.media.DecoderErrorRecord
import com.opencapture.opencine.media.DecoderInputOwnership
import com.opencapture.opencine.media.DecoderRandomAccessHold
import com.opencapture.opencine.media.EncoderPresentPath
import com.opencapture.opencine.media.LiveAccessUnit
import com.opencapture.opencine.media.LiveDecoderTuning
import com.opencapture.opencine.media.CompressedAccessUnitAdmission
import com.opencapture.opencine.media.LivePictureSps
import com.opencapture.opencine.media.LivePipelineCadence
import com.opencapture.opencine.media.LiveVideo
import com.opencapture.opencine.media.LiveVideoCodec
import com.opencapture.opencine.media.LiveViewPresentTiming
import com.opencapture.opencine.media.PresentedFrameClock

/**
 * Best-effort live-view decode via MediaCodec. Access units arrive as Annex-B (the integration
 * strips any vendor marker first). HEVC and AVC; OpenCineMedia `LiveVideo` and `LiveAccessUnit`
 * classify both. [errorJournal] receives each journalable decoder error (first per generation and
 * repeats past the lifetime limit); the app routes it to its diagnostics.
 */
class HevcDecoder(
    private val cadence: LivePipelineCadence = LivePipelineCadence(),
    private val lock: Any = Any(),
    private val errorJournal: (DecoderErrorRecord) -> Unit = {},
) {
    private val inputOwnership = DecoderInputOwnership(lock)
    @Volatile private var active: CodecGeneration? = null
    private var retiring: CodecGeneration? = null
    private val inputErrors = ArrayList<DecoderErrorRecord>()
    private var inputElapsedMs: () -> Long = { SystemClock.elapsedRealtime() }
    private var inputElapsedNanos: () -> Long = { SystemClock.elapsedRealtimeNanos() }

    private var sourceNowNs: () -> Long = System::nanoTime

    /** SIMULATED input and output boundary. A delayed output retains the exact
     * incarnation that originally accepted the bytes, like the native loop. */
    internal fun adoptInputCodecForTest(
        input: HevcInputCodec,
        kind: LiveVideoCodec = LiveVideoCodec.HEVC,
        nowNs: () -> Long = System::nanoTime,
    ): (Long) -> Boolean = synchronized(lock) {
        check(active == null)
        val generation = CodecGeneration(input)
        active = generation
        liveCodec = kind
        decodeLogLeft = 0
        inputElapsedMs = { 1L }
        inputElapsedNanos = { 1_000_000L }
        sourceNowNs = nowNs
        return@synchronized { pts: Long ->
            synchronized(lock) { admitOutputLocked(generation, outputGeneration, pts, 0, nowNs()) }
        }
    }

    private var liveCodec: LiveVideoCodec? = null
    private var pendingCsd: ByteArray? = null
    private var recovery = DecoderRecovery()
    private var softwareStartedAt = 0L
    /** Optional diagnostic preference, applied only if the component supports the stream format. */
    @Volatile var preferredDecoderName: String? = null
    @Volatile var thermalStatus: (() -> Int?)? = null
    private var pendingIdr: ByteArray? = null
    private var ptsUs = 0L
    // Input PTS is strictly increasing within a codec. This fence covers
    // pictures still inside MediaCodec when its input or Surface changes.
    private class OutputGeneration(val surface: Surface?, val retiredThroughUs: Long)
    @Volatile private var outputGeneration = OutputGeneration(null, 0L)
    private val surface: Surface? get() = outputGeneration.surface
    private var decodeLogLeft = 6
    @Volatile var hasFormat = false
        private set
    val randomAccess = DecoderRandomAccessHold()
    val awaitingIdr: Boolean get() = randomAccess.awaitingIdr
    val isConfigured: Boolean get() = active != null
    val hasDecodableReferences: Boolean get() = randomAccess.hasDecodableReferences
    val referenceRecoveryNeeded: Boolean get() = synchronized(lock) { randomAccess.referenceRecoveryNeeded }
    var nalTypesSeen = ""
        private set
    var lastKeyframeAt: Long? = null
        private set
    /** ElapsedRealtime of the last presented picture. Watchdog stall signal. */
    private val presentedClock = PresentedFrameClock()
    val lastPresentedAt: Long? get() = presentedClock.lastPresentedAt
    val currentPresentationAt: Long? get() = presentedClock.currentPresentationAt
    /** Native MediaCodec output callback clock, not GLES present. */
    @Volatile var lastDecoderOutputAt: Long? = null
        private set
    /** Successful synchronous MediaCodec input admission, before any output callback. */
    @Volatile var lastDecoderAcceptedAt: Long? = null
        private set
    /** Last accepted IRAP. Tells the watchdog an enable was already answered. */
    @Volatile var lastIrapAt: Long? = null
        private set

    private fun acceptIrap() {
        randomAccess.onIrapAccepted()
        lastIrapAt = inputElapsedMs()
    }
    @Volatile private var hasSeenNativeOutput = false
    val decoderOutputExpected: Boolean get() = hasSeenNativeOutput
    val isPresentationReady: Boolean
        get() = surface?.isValid == true
    private val _hasPicture = MutableStateFlow(false)
    val hasPicture: StateFlow<Boolean> = _hasPicture.asStateFlow()
    val decoderErrors = AtomicInteger(0)
    val errorLifetime = DecoderErrorLifetime()
    val failedThisGeneration: Boolean get() = errorLifetime.failedThisGeneration
    val framesEnqueued = AtomicInteger(0)
    val framesPresented = AtomicInteger(0)
    @Volatile var pictureWidth = LIVE_WIDTH
        private set
    @Volatile var pictureHeight = LIVE_HEIGHT
        private set
    private val _isVerticalPicture = MutableStateFlow(false)
    val isVerticalPicture: StateFlow<Boolean> = _isVerticalPicture.asStateFlow()
    val pictureAspect: Double
        get() =
            EncoderPresentPath.feedAspect(
                pictureWidth,
                pictureHeight,
                fallback = if (_isVerticalPicture.value) 9.0 / 16.0 else 16.0 / 9.0,
            )
    /** Pocket screen flip: request a new GOP when this AU did not already carry the IDR. */
    var onParameterSetsChanged: (() -> Unit)? = null
    /** Coded raster changed: recreate the ImageReader / OES buffer. */
    var onOutputSizeChanged: ((Int, Int) -> Unit)? = null
    private var builtCsd: ByteArray? = null
    private var pendingParameterChangeEnable = false
    private var configuredWidth = 0
    private var configuredHeight = 0

    /** Keep codec/Surface alive, but require an image produced after foreground. */
    fun beginPresentationProbe(): Long = synchronized(presentedClock) {
        presentedClock.beginProbe(sourceNowNs(), inputElapsedMs())
    }

    /** C2 can present a Surface frame without a dequeue callback. Keep renderer
     * receipts independent of the potentially blocking native input lock. */
    fun notePresented(sourceTimestampNs: Long) {
        synchronized(presentedClock) {
            if (!presentedClock.note(sourceTimestampNs, inputElapsedMs())) return
            framesPresented.incrementAndGet()
        }
        cadence.notePresented(sourceTimestampNs)
        // releaseOutputBuffer stamps the buffer with System.nanoTime(); every
        // present path (Vulkan ImageReader, GLES OES, raw TextureView) hands
        // that same stamp back. This is decoder-out to *submitted for display*:
        // the call lands as soon as the submit returns, so GPU execution, the
        // compositor and scanout are all still ahead of it.
        cadence.noteTransit(LivePipelineCadence.Leg.PRESENT, sourceNowNs() - sourceTimestampNs)
        if (!_hasPicture.value) publishPictureState()
    }

    // A collector may immediately call back into the decoder. Publish outside
    // both the input and clock locks, reading the latest state if reset raced us.
    private fun publishPictureState() = synchronized(_hasPicture) {
        val visible = presentedClock.lastPresentedAt != null
        if (visible && !_hasPicture.value && active?.native != null) Log.i(TAG, "presented first picture")
        _hasPicture.value = visible
    }

    fun attachSurface(next: Surface?) {
        feed {
            if (surface !== next) {
                replaceSurfaceLocked(next)
                val generation = active
                if (next != null && generation?.native != null) {
                    val swapped = runCatching { generation.swapSurface(next) }
                    if (swapped.isFailure) {
                        Log.w(TAG, "setOutputSurface failed; rebuild decoder", swapped.exceptionOrNull())
                        detachCodecLocked()
                    }
                }
            }
            // Detach keeps the codec. A later host can swap its output without
            // starting another input stream or reviving an obsolete presentation.
            if (next != null && !isConfigured) Feed.START else Feed.SKIP
        }
    }

    private fun replaceSurfaceLocked(next: Surface?) {
        if (surface !== next) invalidateOutputLocked(next)
    }

    private fun invalidateOutputLocked(next: Surface? = surface) {
        outputGeneration = OutputGeneration(next, if (active != null) ptsUs else 0L)
        recovery.invalidateEvidence()
        synchronized(presentedClock) { presentedClock.beginEpoch(sourceNowNs()) }
    }

    /** Drop [expected] only if it is still the output; a newer host may already own the decoder. */
    fun detachSurface(expected: Surface) {
        synchronized(lock) { if (surface === expected) replaceSurfaceLocked(null) }
    }

    fun claimInputOwner(): Long = synchronized(lock) {
        invalidateOutputLocked()
        pendingIdr = null
        inputOwnership.claim()
    }

    fun advanceInputEpoch(inputOwner: Long, epoch: Long) = synchronized(lock) {
        val before = inputOwnership.capture()
        inputOwnership.advance(inputOwner, epoch)
        if (before != inputOwnership.capture()) {
            pendingIdr = null
            invalidateOutputLocked()
        }
    }

    fun captureInputOwnership(): DecoderInputOwnership.Token = inputOwnership.capture()

    fun decode(accessUnit: ByteArray): Boolean = decodeInput(accessUnit, null, 0)

    fun decode(accessUnit: ByteArray, inputOwner: Long, epoch: Long): Boolean =
        decodeInput(accessUnit, inputOwner, epoch)

    private fun decodeInput(accessUnit: ByteArray, inputOwner: Long?, epoch: Long): Boolean {
        var size: Pair<Int, Int>? = null
        var requestEnable = false
        var input: DecoderInputOwnership.Token? = null
        val ok = feed {
            val current = inputOwnership.capture()
            if (inputOwner != null && (current.owner != inputOwner || current.epoch != epoch)) return@feed Feed.SKIP
            input = current
            val result = decodeLocked(accessUnit)
            size = lastSizeCallback
            lastSizeCallback = null
            requestEnable = lastEnableCallback
            lastEnableCallback = false
            result
        }
        if (input == null || input != inputOwnership.capture()) return false
        size?.let { onOutputSizeChanged?.invoke(it.first, it.second) }
        if (input != inputOwnership.capture()) return false
        if (requestEnable) onParameterSetsChanged?.invoke()
        return ok && input == inputOwnership.capture()
    }

    private enum class Feed { SKIP, QUEUED, START }

    /** Format changes, surface replacement and starvation can all need a new
     * codec on the same Surface. Release its previous producer before configuring
     * the successor, then recheck the exact input and target after the lock gap. */
    private class Restart(
        val previous: CodecGeneration,
        val target: OutputGeneration,
        val csd: ByteArray,
        val idr: ByteArray?,
    )

    private fun feed(prepare: () -> Feed): Boolean {
        var restart: Restart? = null
        val errors = mutableListOf<DecoderErrorRecord>()
        val queued = mutate {
            val result = when (prepare()) {
                Feed.SKIP -> false
                Feed.QUEUED -> true
                Feed.START -> {
                    val csd = pendingCsd
                    val old = retiring
                    when {
                        csd == null || surface == null -> false
                        old == null -> startLocked(csd)
                        else -> {
                            restart = Restart(old, outputGeneration, csd, pendingIdr)
                            false
                        }
                    }
                }
            }
            errors.addAll(inputErrors)
            inputErrors.clear()
            result
        }
        val accepted = restart?.let { resumeStart(it, errors) } ?: queued
        errors.forEach(errorJournal)
        return accepted
    }

    private fun resumeStart(restart: Restart, errors: MutableList<DecoderErrorRecord>): Boolean {
        // A concurrent feed can also find a generation being stopped. Wait only
        // outside the decoder lock, never from the retiring output loop.
        if (!restart.previous.awaitRelease()) return false
        return mutate {
            if (isConfigured || retiring != null || outputGeneration !== restart.target ||
                pendingCsd !== restart.csd || pendingIdr !== restart.idr
            ) return@mutate false
            val queued = startLocked(restart.csd)
            errors.addAll(inputErrors)
            inputErrors.clear()
            queued
        }
    }

    private fun startLocked(csd: ByteArray): Boolean {
        if (!configure(csd)) return false
        val idr = pendingIdr ?: return false
        return queuePictureLocked(idr, irap = true)
    }

    private fun decodeLocked(accessUnit: ByteArray): Feed {
        val facts = LiveVideo.classify(accessUnit, liveCodec)
        val types = facts.nalTypes
        if (types.isNotEmpty()) nalTypesSeen = mergeTypes(nalTypesSeen, types)
        val idr = facts.randomAccess
        if (idr) lastKeyframeAt = System.currentTimeMillis()
        val csd = facts.parameterSets
        var sizeCallback: Pair<Int, Int>? = null
        if (csd != null) {
            val detected = checkNotNull(facts.detectedCodec)
            val codecChanged = liveCodec != null && detected != liveCodec
            liveCodec = detected
            val changing =
                EncoderPresentPath.parameterSetsChanged(
                    hadFormat = isConfigured || builtCsd != null,
                    previousCsd = builtCsd,
                    nextCsd = csd,
                )
            pendingCsd = csd
            if (changing || codecChanged) pendingIdr = null
            adoptPictureSizeLocked(csd, detected)?.let { parsed ->
                if (changing || parsed.first != configuredWidth || parsed.second != configuredHeight) {
                    sizeCallback = parsed
                }
            }
            val sizeChanged =
                configuredWidth > 1 &&
                    configuredHeight > 1 &&
                    (pictureWidth != configuredWidth || pictureHeight != configuredHeight)
            if (codecChanged || changing &&
                EncoderPresentPath.shouldRebuildDecoderAfterParameterChange(
                    pictureSizeChanged = sizeChanged,
                    accessUnitHasIDR = idr,
                )
            ) {
                handleEncoderFormatChangeLocked(idr, sizeChanged || codecChanged)
            } else if (changing) {
                // In-band updates normally travel with a picture. If the picture is absent
                // or gated, deliver the new sets alone without claiming a decoder frame.
                if (isConfigured && (!facts.hasPicture || !randomAccess.shouldAccept(idr)) &&
                    !queue(csd, keyframe = false, configuration = true)
                ) {
                    if (isConfigured) retireInputLocked()
                    pendingParameterChangeEnable = true
                }
                builtCsd = csd
            }
            if (sizeCallback != null &&
                (pictureWidth != configuredWidth || pictureHeight != configuredHeight)
            ) {
                replaceSurfaceLocked(null)
            }
            lastSizeCallback = sizeCallback
        }
        // A working transport can keep submitting pictures to a component that never
        // produces output. Try the next component before escalating to transport repair.
        if (isConfigured && facts.hasPicture && advanceStarvedDecoderLocked()) {
            pendingParameterChangeEnable = !idr
        }
        if (idr && liveCodec != null) pendingIdr = accessUnit.copyOf()
        if (active?.native != null && (decodeLogLeft > 0 || idr || csd != null)) {
            if (decodeLogLeft > 0) decodeLogLeft -= 1
            Log.i(
                TAG,
                "au nals=$types idr=$idr await=$awaitingIdr cfg=$isConfigured bytes=${accessUnit.size}",
            )
        }
        if (pendingParameterChangeEnable) {
            pendingParameterChangeEnable = false
            // New parameter sets with no IDR in this access unit: ask the host for a new GOP
            // through [onParameterSetsChanged] (the DJI session then applies its own UDP and
            // enable-age checks before it re-enables).
            lastEnableCallback = !idr
        }
        if (!isConfigured) return Feed.START
        if (!facts.hasPicture || !randomAccess.shouldAccept(idr)) return Feed.SKIP
        return if (queuePictureLocked(accessUnit, irap = idr, holdOnMiss = true)) Feed.QUEUED else Feed.SKIP
    }

    private var lastSizeCallback: Pair<Int, Int>? = null
    private var lastEnableCallback = false

    private fun adoptPictureSizeLocked(csd: ByteArray, codecKind: LiveVideoCodec): Pair<Int, Int>? {
        val parsed = LivePictureSps.size(csd, codecKind) ?: return null
        pictureWidth = parsed.width
        pictureHeight = parsed.height
        _isVerticalPicture.value = EncoderPresentPath.isVertical(parsed.width, parsed.height)
        return parsed.width to parsed.height
    }

    /**
     * Pocket screen flip / vertical mode restarts the camera encoder. The old
     * MediaCodec session cannot decode the new GOP.
     */
    private fun handleEncoderFormatChangeLocked(auHasIdr: Boolean, pictureSizeChanged: Boolean) {
        Log.i(TAG, "feed: encoder parameter sets changed ${pictureWidth}x$pictureHeight")
        detachCodecLocked()
        builtCsd = pendingCsd
        errorLifetime.resetLifetime()
        decoderErrors.set(0)
        pendingIdr = null
        pendingParameterChangeEnable = !auHasIdr
        if (EncoderPresentPath.shouldBeginIDRHoldAfterParameterChange(
                pictureSizeChanged = pictureSizeChanged,
                accessUnitHasIDR = auHasIdr,
            )
        ) {
            randomAccess.beginHold()
        }
    }

    private fun advanceStarvedDecoderLocked(): Boolean {
        if (!isConfigured || !recovery.advanceIfStarved(inputElapsedMs(), surface?.isValid == true, currentPresentationAt)) return false
        Log.w(TAG, "output stalled after random access on ${active?.native?.name}, advancing decoder")
        retireInputLocked()
        return true
    }

    private fun retireInputLocked() {
        randomAccess.noteBrokenReferences()
        detachCodecLocked()
        pendingIdr = null
        randomAccess.onNewDecoder()
    }

    private fun readThermalStatus(): Int? = runCatching { thermalStatus?.invoke() }.getOrNull()

    private fun detachCodecLocked() {
        val old = active
        if (old?.native != null) recovery.softwareStats()?.let {
            Log.i(TAG, "$it durationMs=${inputElapsedMs() - softwareStartedAt} thermal=${readThermalStatus()}")
        }
        active = null
        invalidateOutputLocked()
        if (old != null) retiring = old
    }

    /** An output callback can be waiting to acquire [lock] when stop begins.
     * Detach and commit the reference state under the lock, then let that
     * callback observe retirement before joining it. Only the detacher closes. */
    private fun <T> mutate(block: () -> T): T {
        var detached: CodecGeneration? = null
        try {
            return synchronized(lock) {
                val previous = retiring
                try {
                    block()
                } finally {
                    if (previous == null) detached = retiring
                }
            }
        } finally {
            detached?.let { old ->
                try {
                    old.close()
                } finally {
                    synchronized(lock) { retiring = null }
                    old.finishRetirement()
                }
            }
        }
    }

    /** After a GOP-reset enable, ignore P-frames until the next IDR. Keeps the last picture. */
    fun beginIDRHold() {
        synchronized(lock) { randomAccess.beginHold() }
    }

    /** A camera may answer on RX before the successful write returns to the requester. */
    fun beginIDRHoldIfUnanswered(previousIrapAt: Long?) {
        synchronized(lock) {
            if (lastIrapAt == previousIrapAt) randomAccess.beginHold()
        }
    }

    /**
     * UDP is alive and this codec already has valid references: do not wait
     * forever for an IRAP that a PLI did not cut. A new decoder without
     * random access keeps the hold.
     */
    fun endIDRHold(): Boolean = synchronized(lock) { randomAccess.endHold() }

    /** Depacketizer dropped a reference AU. Do not keep feeding dependent P-frames. */
    fun noteReferenceDiscontinuity() {
        synchronized(lock) { randomAccess.noteBrokenReferences() }
    }

    fun noteReferenceDiscontinuity(inputOwner: Long, epoch: Long) {
        inputOwnership.withCurrent(inputOwner, epoch, Unit) { randomAccess.noteBrokenReferences() }
    }

    /**
     * Watchdog decoder repair. Keeps the last picture. Requires an IRAP on the
     * replacement codec. Does not send enable.
     */
    fun rebuildPresentation(): Boolean = mutate { rebuildLocked() }

    private fun rebuildLocked(): Boolean {
        if (!advanceStarvedDecoderLocked()) {
            detachCodecLocked()
            pendingIdr = null
            randomAccess.onNewDecoder()
        }
        errorLifetime.resetLifetime()
        decoderErrors.set(0)
        return surface?.isValid == true
    }

    /** Recheck a queued loss repair atomically with codec mutation: a delivered
     * IRAP may already have restored references since the watchdog snapshot. */
    fun rebuildPresentationIfNeeded(
        referenceLossOnly: Boolean,
        input: DecoderInputOwnership.Token,
    ): Boolean =
        mutate {
            if (input != inputOwnership.capture()) return@mutate false
            if (referenceLossOnly && !randomAccess.referenceRecoveryNeeded) return@mutate false
            rebuildLocked()
            true
        }

    /**
     * SoftAP / codec can stall while backgrounded. Keep the last picture.
     * Do **not** begin an IDR hold here: that dropped every P-frame after
     * Control Center when `0x09/0xa8` was then skipped.
     */
    fun prepareAfterForeground() {
        // Preserve the window and its last image. A dead codec must be rebuilt;
        // replaying a cached IDR from before suspension is not recovery proof.
        mutate {
            detachCodecLocked()
            pendingIdr = null
            randomAccess.reset()
        }
    }

    /** Applies [CodecFailurePolicy] to one codec exception's code and action flags. */
    internal fun onCodecFailure(errorCode: Int, isTransient: Boolean, isRecoverable: Boolean) =
        mutate { onCodecFailureLocked(errorCode, isTransient, isRecoverable) }

    private fun onCodecFailureLocked(
        errorCode: Int,
        isTransient: Boolean,
        isRecoverable: Boolean,
    ): CodecFailureAction {
        val action = CodecFailurePolicy.action(errorCode, isTransient, isRecoverable)
        if (action == CodecFailureAction.REBUILD) {
            // Mark the loss first: a rebuild alone forgets that a picture was established,
            // and only the loss makes the watchdog ask the camera for an IRAP at once.
            retireInputLocked()
        }
        return action
    }

    private fun onCodecFailureLocked(error: Throwable): CodecFailureAction =
        (error as? MediaCodec.CodecException)?.let {
            onCodecFailureLocked(it.errorCode, it.isTransient, it.isRecoverable)
        } ?: CodecFailureAction.REPORT

    /** Drop P-frames until IDR. Do not release the codec; the last frame stays on the surface. */
    fun flushForRecovery() {
        beginIDRHold()
    }

    fun reset() {
        mutate { resetLocked() }
        publishPictureState()
    }

    private fun resetLocked() {
        inputOwnership.invalidate()
        detachCodecLocked()
        recovery = DecoderRecovery()
        lastIrapAt = null
        liveCodec = null
        hasFormat = false
        builtCsd = null
        pendingParameterChangeEnable = false
        pictureWidth = LIVE_WIDTH
        pictureHeight = LIVE_HEIGHT
        _isVerticalPicture.value = false
        configuredWidth = 0
        configuredHeight = 0
        randomAccess.reset()
        errorLifetime.resetLifetime()
        nalTypesSeen = ""
        lastKeyframeAt = null
        lastDecoderOutputAt = null
        lastDecoderAcceptedAt = null
        hasSeenNativeOutput = false
        synchronized(presentedClock) {
            presentedClock.reset(sourceNowNs())
            framesPresented.set(0)
        }
        pendingCsd = null
        pendingIdr = null
        ptsUs = 0L
        framesEnqueued.set(0)
        decoderErrors.set(0)
        replaceSurfaceLocked(null)
    }

    private fun configure(csd: ByteArray): Boolean {
        if (isConfigured) return true
        val target = surface ?: return false
        if (!target.isValid) return false
        val detected = liveCodec ?: return false
        var decoder: MediaCodec? = null
        // The call in flight when the block throws, for the incident (PA-1V).
        var call = DecoderErrorCall.CONFIGURE
        return try {
            val mime =
                if (detected == LiveVideoCodec.AVC) MediaFormat.MIMETYPE_VIDEO_AVC
                else MediaFormat.MIMETYPE_VIDEO_HEVC
            fun buildFormat(lowLatency: Boolean): MediaFormat {
                val format = MediaFormat.createVideoFormat(mime, pictureWidth, pictureHeight)
                format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, CompressedAccessUnitAdmission.MAX_BYTES)
                format.setInteger(MediaFormat.KEY_FRAME_RATE, LiveViewPresentTiming.FRAME_RATE_HINT)
                format.setInteger(MediaFormat.KEY_OPERATING_RATE, LiveViewPresentTiming.OPERATING_RATE)
                format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                // The version check repeats what LiveDecoderTuning already decided
                // so lint can see the guard next to the key.
                if (lowLatency && Build.VERSION.SDK_INT >= 30) {
                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
                // Do not stamp KEY_COLOR_*: Pocket VUI is unspecified (transfer=255).
                // Forcing BT.709 limited made C2 apply a matrix the bitstream did not
                // ask for (posterized shadows / colour shifts vs iOS VT).
                if (detected == LiveVideoCodec.AVC) {
                    val (sps, pps) = LiveAccessUnit.splitAvcCsd(csd)
                    format.setByteBuffer("csd-0", ByteBuffer.wrap(sps))
                    if (pps != null) format.setByteBuffer("csd-1", ByteBuffer.wrap(pps))
                } else {
                    format.setByteBuffer("csd-0", ByteBuffer.wrap(csd))
                }
                return format
            }
            call = DecoderErrorCall.CREATE_CODEC
            val available = compatibleDecoders(MediaFormat.createVideoFormat(mime, pictureWidth, pictureHeight))
            val candidates = recovery.order(mime, pictureWidth, pictureHeight, available, preferredDecoderName)
            var lastFailure: Exception? = null
            for (candidate in candidates) {
                var lowLatency = LiveDecoderTuning.lowLatencyRequested(Build.VERSION.SDK_INT)
                while (target.isValid) {
                    try {
                        call = DecoderErrorCall.CREATE_CODEC
                        val attempt = MediaCodec.createByCodecName(candidate.name)
                        decoder = attempt
                        call = DecoderErrorCall.CONFIGURE
                        attempt.configure(buildFormat(lowLatency), target, null, 0)
                        call = DecoderErrorCall.START
                        attempt.start()
                        recovery.started(candidate)
                        softwareStartedAt = inputElapsedMs()
                        Log.i(TAG, "decoder ${candidate.name} software=${candidate.software} " +
                            "${pictureWidth}x$pictureHeight lowLatency=$lowLatency thermal=${readThermalStatus()}")
                        break
                    } catch (e: Exception) {
                        val failed = decoder
                        decoder = null
                        val _ = runCatching { failed?.release() }
                        lastFailure = e
                        val code = (e as? MediaCodec.CodecException)?.errorCode
                        Log.w(TAG, "decoder ${candidate.name} failed $call lowLatency=$lowLatency", e)
                        if (call != DecoderErrorCall.CONFIGURE ||
                            !LiveDecoderTuning.retryWithoutLowLatency(lowLatency, code)) break
                        lowLatency = false
                    }
                }
                if (decoder != null) break
            }
            val created = decoder ?: throw (lastFailure ?: IllegalStateException("No compatible decoder for $mime"))
            val generation = CodecGeneration(created)
            active = generation
            hasFormat = true
            builtCsd = pendingCsd
            configuredWidth = pictureWidth
            configuredHeight = pictureHeight
            randomAccess.onNewDecoder()
            errorLifetime.resetLifetime()
            errorLifetime.bumpFormatGeneration()
            decoderErrors.set(0)
            generation.startOutput(::drainOutput)
            true
        } catch (e: Exception) {
            val failed = decoder
            if (failed != null && active?.native === failed) {
                detachCodecLocked()
            } else {
                val _ = runCatching { failed?.stop() }
                val _ = runCatching { failed?.release() }
            }
            noteError(DecoderErrorOrigin.CONFIGURE, call, e)
            false
        }
    }

    private fun drainOutput(generation: CodecGeneration, codec: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        while (active === generation) {
            val index =
                try {
                    codec.dequeueOutputBuffer(info, 10_000)
                } catch (error: Exception) {
                    val action = noteOutputError(
                        generation, DecoderErrorOrigin.OUTPUT, DecoderErrorCall.DEQUEUE_OUTPUT, error,
                    )
                    if (action != CodecFailureAction.RETRY) break
                    // ponytail: fixed 10 ms pause so a persisting transient
                    // error cannot spin; a backoff if field data asks for one.
                    val _ = runCatching { Thread.sleep(TRANSIENT_RETRY_MS) }
                    continue
                }
            // Stamp before ownership admission. A stamp taken before retirement
            // is rejected by the replacement presentation probe even if release races it.
            val target = outputGeneration
            val stamp = sourceNowNs()
            if (active !== generation) break
            when {
                index >= 0 -> {
                    // The same stamp comes back through notePresented.
                    val admitted = synchronized(lock) {
                        if (active !== generation) break
                        target.surface != null && admitOutputLocked(
                            generation, target, info.presentationTimeUs, info.flags, stamp,
                        )
                    }
                    runCatching {
                        generation.releaseOutput(index, stamp) {
                            admitted && active === generation && target === outputGeneration
                        }
                    }.onFailure { error ->
                        noteOutputError(
                            generation, DecoderErrorOrigin.OUTPUT_RELEASE,
                            DecoderErrorCall.RELEASE_OUTPUT, error, target,
                        )
                    }
                }
                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    synchronized(lock) {
                        if (active === generation && target === outputGeneration) {
                            hasFormat = true
                            Log.i(TAG, "output format changed")
                        }
                    }
                }
            }
        }
    }

    private fun ownsInput(generation: CodecGeneration, source: DecoderInputOwnership.Token): Boolean =
        active === generation && inputOwnership.capture() == source

    /** Commit reference facts only to the codec/source that attempted this picture. */
    private fun queuePictureLocked(
        accessUnit: ByteArray, irap: Boolean, holdOnMiss: Boolean = false,
    ): Boolean {
        val started = active ?: return false
        val source = inputOwnership.capture()
        val queued = queue(accessUnit, irap)
        if (!ownsInput(started, source)) return false
        if (queued && irap) acceptIrap()
        // A dropped frame is a missing reference; only this admitted source may lose it.
        if (!queued && holdOnMiss) randomAccess.noteBrokenReferences()
        return queued
    }

    private fun queue(
        accessUnit: ByteArray, keyframe: Boolean, configuration: Boolean = false, retried: Boolean = false,
    ): Boolean {
        val generation = active ?: return false
        val decoder = generation.input
        val source = inputOwnership.capture()
        var outstanding = false
        var call = DecoderErrorCall.DEQUEUE_INPUT
        return try {
            val index = decoder.dequeueInputBuffer(LiveViewPresentTiming.inputWaitUs(keyframe))
            outstanding = index >= 0
            if (!ownsInput(generation, source)) return false
            if (index < 0) {
                cadence.inputMiss()
                Log.w(TAG, "no input buffer (nals=$nalTypesSeen)")
                return false
            }
            call = DecoderErrorCall.GET_INPUT_BUFFER
            val buffer = checkNotNull(decoder.getInputBuffer(index)) { "Missing dequeued input buffer" }
            if (!ownsInput(generation, source)) return false
            call = DecoderErrorCall.FILL_INPUT
            buffer.clear()
            require(buffer.remaining() >= accessUnit.size) {
                "Access unit of ${accessUnit.size} bytes exceeds input capacity ${buffer.remaining()}"
            }
            buffer.put(accessUnit)
            val flags = when {
                configuration -> MediaCodec.BUFFER_FLAG_CODEC_CONFIG
                keyframe -> MediaCodec.BUFFER_FLAG_KEY_FRAME
                else -> 0
            }
            val pts = LiveViewPresentTiming.ptsUs(inputElapsedNanos(), ptsUs)
            ptsUs = pts
            call = DecoderErrorCall.QUEUE_INPUT
            decoder.queueInputBuffer(index, accessUnit.size, pts, flags)
            outstanding = false
            if (!ownsInput(generation, source)) return false
            if (configuration) return true
            val now = inputElapsedMs()
            lastDecoderAcceptedAt = now
            if (surface?.isValid == true) recovery.submitted(now, keyframe)
            cadence.note(LivePipelineCadence.Stage.SUBMIT)
            framesEnqueued.incrementAndGet()
            true
        } catch (e: Exception) {
            if (!ownsInput(generation, source)) return false
            noteError(DecoderErrorOrigin.QUEUE, call, e, inputIsIrap = keyframe)
            if (outstanding) return false
            // Callers hold the codec lock. Only the captured codec may recover or retry.
            val action = decoder.failure(e)?.let {
                onCodecFailureLocked(it.errorCode, it.isTransient, it.isRecoverable)
            } ?: CodecFailureAction.REPORT
            action == CodecFailureAction.RETRY && !retried && ownsInput(generation, source)
                && queue(accessUnit, keyframe, configuration, retried = true)
        } finally {
            // An input index cannot be cancelled. A failed queue has indeterminate ownership.
            // Retire that component even if the source epoch changed during a native call.
            if (outstanding && active === generation) retireInputLocked()
        }
    }

    /** Count a decoded picture only for its original input and destination.
     * The renderer later returns [stampNs] as separate presentation evidence. */
    private fun admitOutputLocked(
        generation: CodecGeneration, target: OutputGeneration, submittedUs: Long, flags: Int, stampNs: Long,
    ): Boolean {
        if (active !== generation || outputGeneration !== target) return false
        if (target.retiredThroughUs > 0 && submittedUs <= target.retiredThroughUs) return false
        cadence.noteOutput(stampNs)
        if (submittedUs > 0L && flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
            val nowUs = inputElapsedNanos() / 1_000L
            cadence.noteTransit(LivePipelineCadence.Leg.DECODE, (nowUs - submittedUs) * 1_000L)
        }
        hasSeenNativeOutput = true
        lastDecoderOutputAt = inputElapsedMs()
        recovery.output()
        return true
    }

    private fun noteOutputError(
        generation: CodecGeneration,
        origin: DecoderErrorOrigin,
        call: DecoderErrorCall,
        error: Throwable,
        target: OutputGeneration? = null,
    ): CodecFailureAction {
        val (record, action) = mutate {
            if (active !== generation || (target != null && outputGeneration !== target)) return@mutate null
            recordError(origin, call, error) to onCodecFailureLocked(error)
        } ?: return CodecFailureAction.REPORT
        // The admitted record retains its original generation. Host callbacks do not run under
        // the codec lock and cannot mutate a replacement decoder's error lifetime.
        record?.let(errorJournal)
        return action
    }

    private fun noteError(
        origin: DecoderErrorOrigin,
        call: DecoderErrorCall,
        error: Throwable,
        inputIsIrap: Boolean? = null,
    ) {
        recordError(origin, call, error, inputIsIrap)?.let(inputErrors::add)
    }

    private fun recordError(
        origin: DecoderErrorOrigin,
        call: DecoderErrorCall,
        error: Throwable,
        inputIsIrap: Boolean? = null,
    ): DecoderErrorRecord? {
        decoderErrors.incrementAndGet()
        val now = inputElapsedMs()
        val code =
            (error as? MediaCodec.CodecException)?.let { "codec:${it.errorCode}" }
                ?: error.javaClass.simpleName
        val record =
            DecoderErrorRecord(
                origin = origin,
                code = code,
                generation = errorLifetime.generation,
                formatGeneration = errorLifetime.formatGeneration,
                codec = liveCodec?.name,
                width = pictureWidth,
                height = pictureHeight,
                inputIsIrap = inputIsIrap,
                lastOutputAgeMs = lastDecoderOutputAt?.let { now - it },
                atElapsedMs = now,
                call = call,
            )
        return errorLifetime.note(record, now)
    }

    private fun mergeTypes(existing: String, incoming: String): String {
        val set = existing.split(',').filter { it.isNotBlank() }.toMutableSet()
        set.addAll(incoming.split(',').filter { it.isNotBlank() })
        return set.sorted().joinToString(",")
    }

    companion object {
        private const val TAG = "HevcDecoder"
        private const val LIVE_WIDTH = 1280
        private const val LIVE_HEIGHT = 720
        private const val TRANSIENT_RETRY_MS = 10L
    }
}
