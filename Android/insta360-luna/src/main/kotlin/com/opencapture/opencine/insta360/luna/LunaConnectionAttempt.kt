package com.opencapture.opencine.insta360.luna

import com.opencapture.opencine.media.MediaBrowseBinding
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** Serializes use of the phone's network binding, even across three rapid replacements.
 * The current handle changes synchronously, before Main.immediate can publish a phase. */
internal class LunaConnectionSupervisor(private val scope: CoroutineScope) {
    private val network = Mutex()
    @Volatile var generation = 0L
        private set
    @Volatile var current: LunaConnectionAttempt? = null
        private set

    fun replace(camera: String, route: LunaRoute?): LunaConnectionAttempt {
        val old = current
        val next = LunaConnectionAttempt(camera, route, ++generation)
        current = next
        old?.retire()
        return next
    }

    fun disconnect() {
        val old = current
        current = null
        generation++
        old?.retire()
    }

    fun start(owner: LunaConnectionAttempt, run: suspend LunaConnectionAttempt.() -> Unit) {
        owner.start(scope.launch(start = CoroutineStart.LAZY) {
            network.withLock {
                // A recovery deadline cancels the public job directly. Unblock native
                // connect/read/write even when a child is still in Dispatchers.IO.
                val interrupt = launch(start = CoroutineStart.UNDISPATCHED) {
                    try { awaitCancellation() } finally { owner.closeSocket() }
                }
                try {
                    owner.run()
                } finally {
                    interrupt.cancel()
                    owner.dispose()
                }
            }
        })
    }

    /** Commissioning hands the same Bluetooth link from approval to the move. A late
     * result or cancellation can only dispose that step's own attempt. */
    suspend fun <T> step(owner: LunaConnectionAttempt, run: suspend LunaConnectionAttempt.() -> T): T {
        currentCoroutineContext().ensureActive()
        val task = scope.async(start = CoroutineStart.LAZY) {
            network.withLock { owner.run() }
        }
        owner.start(task)
        try {
            val result = task.await()
            if (current !== owner) throw CancellationException()
            return result
        } catch (error: Throwable) {
            owner.retire()
            throw error
        }
    }
}

/** Everything with a physical link lifetime belongs to this dial, never to its successor.
 * The main thread transfers ownership. The socket may arrive on IO after cancellation. */
internal class LunaConnectionAttempt(val camera: String, val route: LunaRoute?, val generation: Long) {
    class Authorized(val link: LunaChannel, val serial: String, val credentials: ByteArray)

    @Volatile var job: Job? = null
        private set
    @Volatile private var retired = false
    val active: Boolean get() = !retired && job?.isActive == true
    private val socket = AtomicReference<Socket?>()
    var gatt: LunaGatt? = null
    var stationAuthorization: Authorized? = null
    @Volatile var channel: LunaChannel? = null
    val lastVideoAt = AtomicLong()
    private val stall = LunaFeedStall()
    private val restart = Mutex()
    private var resumedAtMs = 0L
    var sceneActive = true
        private set
    @Volatile var livePaused = false
    var mediaPausedBinding: MediaBrowseBinding? = null
    var keyframeJob: Job? = null
    var settingsRefresh: Job? = null

    fun sceneChanged(active: Boolean, nowMs: Long) {
        if (sceneActive == active) return
        sceneActive = active
        // Suspended time is not evidence of a stall or of a new picture.
        if (active) resumedAtMs = nowMs
    }

    /** The same lifetime governs first video, repair and the media browser's live return. */
    fun repair(nowMs: Long, recording: () -> Boolean): LunaFeedStall.Action {
        if (!active || !sceneActive || livePaused) return LunaFeedStall.Action.NONE
        val silence = (nowMs - maxOf(lastVideoAt.get(), resumedAtMs)) / 1_000.0
        val protectingTake = silence > LunaFeedStall.RESTART_AFTER && recording()
        // A late frame must not reset the ladder while a restart is still on the wire.
        val ceiling = if (protectingTake) LunaFeedStall.RECORDING_ESCALATE_AFTER else LunaFeedStall.ESCALATE_AFTER
        if (restart.isLocked && silence <= ceiling) return LunaFeedStall.Action.NONE
        return stall.tick(silence, nowMs / 1_000.0, protectingTake)
    }

    suspend fun restartLive(returningFromMedia: Boolean = false) = restart.withLock {
        val link = channel ?: return@withLock
        fun allowed() = active && channel === link && (returningFromMedia || (sceneActive && !livePaused))
        try {
            if (!allowed()) return@withLock
            val _ = runCatching { link.request(LunaControl.stopLive.code, LunaControl.stopLive.body) }
            if (!allowed()) return@withLock
            if (returningFromMedia) {
                lastVideoAt.set(android.os.SystemClock.elapsedRealtime())
                livePaused = false
            }
            val wake = LunaControl.accessCameraFileState(LunaControl.SHOOTING_VIEW_ACCESS_STATE)
            val _ = runCatching { link.request(wake.code, wake.body) }
            if (allowed()) {
                val _ = runCatching { link.request(LunaControl.startLive.code, LunaControl.startLive.body) }
            }
        } finally {
            if (!returningFromMedia) stall.restartFinished()
        }
    }

    fun start(task: Job) {
        if (retired) {
            task.cancel()
            return
        }
        job = task
        task.start()
    }

    suspend fun openSocket(host: String, port: Int, open: () -> Socket): Socket = withContext(Dispatchers.IO) {
        val candidate = open()
        try {
            socket.getAndSet(candidate)?.close()
            ensureActive()
            candidate.tcpNoDelay = true
            candidate.soTimeout = 10_000
            candidate.connect(InetSocketAddress(host, port), 8_000)
            candidate
        } catch (error: Throwable) {
            closeSocket()
            throw error
        }
    }

    fun closeSocket() {
        val _ = runCatching { socket.getAndSet(null)?.close() }
    }

    fun closeBluetooth() {
        stationAuthorization = null
        gatt?.close()
        gatt = null
    }

    fun retire() {
        if (retired) return
        retired = true
        job?.cancel()
        dispose()
    }

    fun dispose() {
        keyframeJob?.cancel()
        settingsRefresh?.cancel()
        closeSocket()
        closeBluetooth()
        channel?.close()
        channel = null
    }
}
