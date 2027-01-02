package com.opencapture.opencine.streaming

import android.util.Log
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

/**
 * One live stream on Android: it drives the shared run controller ([StreamingNativeApi]) with a
 * socket, the encoders, a frame clock at the output rate and the picture source.
 *
 * Everything runs on [scheduler]'s one thread. The picture source renders into the video
 * encoder's surface on each output frame while live (the newest picture, repeated or skipped to
 * hold the rate, a slate after 2 seconds without pictures); microphone audio goes through
 * [submitAudio] from any thread. It sends no camera command and touches no monitor state, so a
 * stream failure stays inside the stream. The stream key is handed to the engine at [start] and
 * kept nowhere here.
 */
class StreamPublisher(
    private val native: StreamingNativeApi,
    private val format: StreamOutputFormat,
    presetId: String,
    enteredServerUrl: String,
    streamKey: String,
    private val crop: Boolean,
    private val picture: StreamPictureSource?,
    private val video: StreamVideoEncoder,
    private val audio: StreamAudioEncoder?,
    private val connect: (host: String, port: Int, tls: Boolean) -> StreamConnection =
        { host, port, tls -> SocketStreamConnection(host, port, tls) },
    private val clock: () -> Long = System::nanoTime,
    private val scheduler: StreamScheduler = StreamScheduler.serial(),
) {
    private val mutableStatus = MutableStateFlow(StreamStatus.CONNECTING)

    /** The latest status; ended once the stream stops, is refused or gives up. */
    val status: StateFlow<StreamStatus> = mutableStatus.asStateFlow()

    /** Whether the stream travels encrypted; known after [start]. */
    @Volatile var encrypted: Boolean = true
        private set

    // The caller reserves the native owner synchronously. The scheduler alone acquires and
    // releases the media resources. Stop can retire the reservation before begin runs.
    private sealed class Lifetime(val owner: String? = null) {
        class Ready(val preset: String, val server: String, val key: String) : Lifetime()
        class Starting(val id: String) : Lifetime(id)
        class Running(val id: String, val startNs: Long) : Lifetime(id)
        class Stopping(owner: String?) : Lifetime(owner)
        data object Closed : Lifetime()
    }

    @Volatile private var lifetime: Lifetime = Lifetime.Ready(presetId, enteredServerUrl, streamKey)
    private val owner: String? get() = (lifetime as? Lifetime.Running)?.id

    // Confined to the scheduler thread.
    private var connection: StreamConnection? = null
    private var generation = 0
    private val pacer = StreamFramePacer()
    private var attached: StreamPictureSource? = null
    private var frameTimer: StreamScheduler.Cancellable? = null
    private var tickTimer: StreamScheduler.Cancellable? = null
    private var wake: StreamScheduler.Cancellable? = null

    /** Checks the destination once. A rejected request also releases the supplied encoders. */
    @Synchronized
    fun start(): StreamDestinationCheck {
        val request = lifetime as? Lifetime.Ready
            ?: return StreamDestinationCheck.Invalid(StreamDestinationProblem.INVALID_SERVER_URL)
        val reply = runCatching {
            JSONObject(native.create(request.preset, request.server, request.key, format.toJson(), clock()))
        }.getOrNull()
        val id = reply?.optString("owner")?.takeIf { it.isNotEmpty() }
        if (reply == null || id == null) {
            stop()
            mutableStatus.value = StreamStatus.ENDED
            return StreamDestinationCheck.Invalid(StreamDestinationProblem.fromWire(reply?.optString("error")))
        }
        encrypted = reply.optBoolean("tls", true)
        val reservation = Lifetime.Starting(id)
        lifetime = reservation
        scheduler.execute { begin(reservation) }
        return StreamDestinationCheck.Ok(encrypted)
    }

    /** Ends the stream politely. Safe before start, during acquisition and after release. */
    @Synchronized
    fun stop() {
        val current = lifetime
        if (current is Lifetime.Stopping || current is Lifetime.Closed) return
        val id = current.owner
        lifetime = Lifetime.Stopping(id)
        scheduler.execute {
            if (lifetime !is Lifetime.Stopping) return@execute
            try {
                id?.let { apply(native.stop(it, clock())) }
            } finally {
                finish()
            }
        }
    }

    /** Interleaved 16-bit PCM at the format's rate and channels, from any thread. */
    fun submitAudio(pcm: ShortArray, frames: Int) {
        val running = lifetime as? Lifetime.Running ?: return
        audio?.encode(pcm, frames, ((clock() - running.startNs) / 1_000_000).toInt())
    }

    private fun begin(reservation: Lifetime.Starting) {
        if (lifetime !== reservation) return
        val start = clock()
        try {
            video.start(start) { packet -> scheduler.execute { publish(packet) } }
            if (lifetime !== reservation) return
            audio?.start { packet -> scheduler.execute { publish(packet) } }
            if (lifetime !== reservation) return
            val surface = video.inputSurface
            if (picture != null && surface != null) {
                // A failed attach can already have installed a surface. An unattempted one
                // belongs to another run and must never be detached here.
                attached = picture
                picture.attach(surface, format.width, format.height, crop) {
                    scheduler.execute { pacer.submit(clock()) }
                }
            }
            synchronized(this) {
                if (lifetime !== reservation) return
                lifetime = Lifetime.Running(reservation.id, start)
            }
            apply(native.start(reservation.id))
            if (owner == null) return
            val frameNs = (1_000_000_000.0 / format.framesPerSecond.coerceAtLeast(1.0)).toLong()
            frameTimer = scheduler.repeat(frameNs) { emitFrame() }
            tickTimer = scheduler.repeat(1_000_000_000) { owner?.let { apply(native.tick(it, clock())) } }
        } catch (error: Exception) {
            finish()
            Log.w(TAG, "stream did not start (${error.javaClass.simpleName})")
        }
    }

    private fun emitFrame() {
        if (owner == null || status.value.phase != StreamPhase.Live) return
        val now = clock()
        attached?.draw(now, slate = pacer.frame(now) == StreamFramePacer.Frame.SLATE)
    }

    private fun publish(packet: StreamMediaPacket) {
        val id = owner ?: return
        val now = clock()
        apply(
            when (packet) {
                is StreamMediaPacket.VideoConfig -> native.publishVideoConfig(id, packet.sps, packet.pps, now)
                is StreamMediaPacket.Video ->
                    native.publishVideo(id, packet.annexB, packet.isKeyframe, packet.decodeMs, packet.presentMs, now)
                is StreamMediaPacket.AudioConfig -> native.publishAudioConfig(id, packet.audioSpecificConfig, now)
                is StreamMediaPacket.Audio -> native.publishAudio(id, packet.raw, packet.presentMs, now)
            },
        )
    }

    private fun handle(event: StreamConnectionEvent, from: Int) {
        val id = owner ?: return
        if (from != generation) return
        val now = clock()
        when (event) {
            StreamConnectionEvent.Opened -> apply(native.connected(id, now))
            is StreamConnectionEvent.Received -> apply(native.received(id, event.bytes, now))
            is StreamConnectionEvent.Wrote -> apply(native.wrote(id, event.count, now))
            StreamConnectionEvent.Lost -> {
                connection = null
                apply(native.connectionLost(id, now))
            }
        }
    }

    private fun apply(bytes: ByteArray) {
        if (lifetime is Lifetime.Closed) return
        val reply = StreamRunReply.decode(bytes)
        for (action in reply.actions) {
            when (action) {
                is StreamAction.Connect -> {
                    connection?.close()
                    generation += 1
                    val opened = connect(action.host, action.port, encrypted)
                    val from = generation
                    connection = opened
                    opened.open { event -> scheduler.execute { handle(event, from) } }
                }
                is StreamAction.Write -> connection?.write(action.bytes)
                StreamAction.Disconnect -> {
                    generation += 1
                    connection?.close()
                    connection = null
                }
                is StreamAction.SetVideoBitrate -> video.setBitrate(action.bps)
                StreamAction.RequestKeyframe -> video.requestKeyframe()
                is StreamAction.Wake -> {
                    wake?.cancel()
                    wake = scheduler.schedule(action.atNs - clock()) {
                        owner?.let { apply(native.tick(it, clock())) }
                    }
                }
            }
        }
        if (reply.status.phase is StreamPhase.Ended) finish(reply.status)
        else if (owner != null) mutableStatus.value = reply.status
    }

    /** Retire admission first. Publish the terminal status only after the tap is reusable. */
    private fun finish(status: StreamStatus = StreamStatus.ENDED) {
        val id = synchronized(this) {
            val current = lifetime
            if (current is Lifetime.Closed) return
            lifetime = Lifetime.Closed
            current.owner
        }
        frameTimer?.cancel()
        tickTimer?.cancel()
        wake?.cancel()
        generation += 1
        val _ = runCatching { connection?.close() }
        connection = null
        val _ = runCatching { attached?.detach() }
        attached = null
        val _ = runCatching { audio?.release() }
        val _ = runCatching { video.release() }
        val _ = runCatching { id?.let { native.close(it) } }
        mutableStatus.value = status
        scheduler.shutdown()
    }

    private companion object {
        const val TAG = "OpenCineStream"
    }
}
