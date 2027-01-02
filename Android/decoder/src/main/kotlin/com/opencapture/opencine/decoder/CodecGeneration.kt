package com.opencapture.opencine.decoder

import android.media.MediaCodec
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch

/** Input indices belong to the generation that dequeued them. */
internal interface HevcInputCodec {
    fun dequeueInputBuffer(waitUs: Long): Int
    fun getInputBuffer(index: Int): ByteBuffer?
    fun queueInputBuffer(index: Int, size: Int, ptsUs: Long, flags: Int)
    fun stop()
    fun failure(error: Exception): HevcInputFailure?
}

internal data class HevcInputFailure(val errorCode: Int, val isTransient: Boolean, val isRecoverable: Boolean)

private class NativeHevcInputCodec(private val native: MediaCodec) : HevcInputCodec {
    override fun stop() = native.stop()
    override fun dequeueInputBuffer(waitUs: Long) = native.dequeueInputBuffer(waitUs)
    override fun getInputBuffer(index: Int) = native.getInputBuffer(index)
    override fun queueInputBuffer(index: Int, size: Int, ptsUs: Long, flags: Int) =
        native.queueInputBuffer(index, 0, size, ptsUs, flags)
    override fun failure(error: Exception) = (error as? MediaCodec.CodecException)?.let {
        HevcInputFailure(it.errorCode, it.isTransient, it.isRecoverable)
    }
}

/** One incarnation, even if a component or input adapter is reused. Only the
 * mutation that detached it may tear it down. Never join our own output loop. */
internal class CodecGeneration private constructor(val input: HevcInputCodec, val native: MediaCodec?) {
    constructor(codec: MediaCodec) : this(NativeHevcInputCodec(codec), codec)
    constructor(input: HevcInputCodec) : this(input, null)

    private var output: Thread? = null
    private val released = CountDownLatch(1)

    fun startOutput(drain: (CodecGeneration, MediaCodec) -> Unit) {
        val codec = checkNotNull(native)
        val thread = Thread({ drain(this, codec) }, "opc.hevc.out")
        output = thread
        thread.isDaemon = true
        thread.start()
    }

    // A render decision and the native release must target the same Surface.
    // The output side reads only volatile tokens here, never the decoder lock.
    @Synchronized fun swapSurface(next: Surface) = checkNotNull(native).setOutputSurface(next)

    @Synchronized fun releaseOutput(index: Int, stampNs: Long, render: () -> Boolean) {
        val codec = checkNotNull(native)
        if (render()) codec.releaseOutputBuffer(index, stampNs)
        else codec.releaseOutputBuffer(index, false)
    }

    fun awaitRelease(): Boolean {
        if (Thread.currentThread() === output) return released.count == 0L
        return try {
            released.await()
            true
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }

    fun finishRetirement() = released.countDown()

    fun close() {
        val _ = runCatching { input.stop() }
        val thread = output
        if (thread != null && thread !== Thread.currentThread()) {
            thread.interrupt()
            val _ = runCatching { thread.join(400) }
        }
        val _ = runCatching { native?.release() }
    }
}
