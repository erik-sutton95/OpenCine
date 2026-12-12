package com.opencapture.opencine.appkit

import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import androidx.core.graphics.createBitmap
import com.opencapture.opencine.media.MonitorTimelapseCodec
import com.opencapture.opencine.media.MonitorTimelapseFrame
import com.opencapture.opencine.media.MonitorTimelapseGeometry
import com.opencapture.opencine.media.MonitorTimelapseSettings
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.ceil
import kotlin.math.max

/** Why a timelapse video was not made. */
public class MonitorTimelapseException(public val failure: Failure, message: String) : IllegalStateException(message) {
    public enum class Failure {
        /** No shot had a file that decodes. */
        NO_FRAMES,
        /** The encoder refused the settings or the file. */
        WRITER,
        /** The caller stopped it. */
        CANCELLED,
    }
}

/**
 * Makes a timelapse video from a finished sequence: each shot's file (as the settings' source picks
 * it) decoded upright, placed by the framing on a black frame, and encoded in order as an MP4. Twin
 * of the Swift `MonitorTimelapseAssembler` (AVAssetWriter); here MediaCodec and MediaMuxer.
 * `BitmapFactory` reads no camera RAW, so a RAW-originals video uses each shot's JPEG or preview.
 */
public object MonitorTimelapseAssembler {
    private const val TIMEOUT_US = 10_000L

    /**
     * Writes the video to [output], replacing what is there, and returns how many frames it holds.
     * A shot none of whose files decode is left out. Blocking; call it off the main thread.
     * [isCancelled] is polled between frames; a cancelled or failed write leaves no file.
     */
    public fun assemble(
        frames: List<MonitorTimelapseFrame>, settings: MonitorTimelapseSettings, output: File,
        progress: (Double) -> Unit = {}, isCancelled: () -> Boolean = { false },
    ): Int {
        output.parentFile?.mkdirs()
        output.delete()
        val size = settings.outputSize
        val mime = if (settings.codec == MonitorTimelapseCodec.HEVC) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        val format = MediaFormat.createVideoFormat(mime, size.width, size.height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            setInteger(MediaFormat.KEY_BIT_RATE, settings.bitsPerSecond)
            setInteger(MediaFormat.KEY_FRAME_RATE, settings.frameRate)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
        }
        var written = 0
        var completed = false
        val encoder = try { MediaCodec.createEncoderByType(mime) } catch (error: Exception) {
            throw MonitorTimelapseException(MonitorTimelapseException.Failure.WRITER, error.message ?: "No $mime encoder.")
        }
        val muxer = MediaMuxer(output.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val canvas = TimelapseCanvas(size)
        try {
            try {
                encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                encoder.start()
            } catch (error: Exception) {
                throw MonitorTimelapseException(MonitorTimelapseException.Failure.WRITER,
                    error.message ?: "The encoder refused these settings.")
            }
            written = encode(encoder, muxer, frames, settings, canvas, progress, isCancelled)
            completed = true
        } finally {
            canvas.release()
            val _ = runCatching { encoder.stop() }
            encoder.release()
            val _ = runCatching { muxer.stop() }
            muxer.release()
            if (!completed || written == 0) output.delete()
        }
        if (written == 0) throw MonitorTimelapseException(MonitorTimelapseException.Failure.NO_FRAMES, "No shot could be decoded.")
        return written
    }

    private fun encode(
        encoder: MediaCodec, muxer: MediaMuxer, frames: List<MonitorTimelapseFrame>, settings: MonitorTimelapseSettings,
        canvas: TimelapseCanvas, progress: (Double) -> Unit, isCancelled: () -> Boolean,
    ): Int {
        val info = MediaCodec.BufferInfo()
        val remaining = frames.iterator()
        val size = settings.outputSize
        var processed = 0
        var written = 0
        var inputDone = false
        var track = -1
        while (true) {
            if (isCancelled()) throw MonitorTimelapseException(MonitorTimelapseException.Failure.CANCELLED, "Cancelled.")
            if (!inputDone) {
                val index = encoder.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    var pixels: IntArray? = null
                    while (pixels == null && remaining.hasNext()) {
                        if (isCancelled()) throw MonitorTimelapseException(MonitorTimelapseException.Failure.CANCELLED, "Cancelled.")
                        pixels = canvas.draw(settings.source.candidates(remaining.next()), settings)
                        processed += 1
                        progress(processed.toDouble() / max(1, frames.size))
                    }
                    val pts = MonitorTimelapseGeometry.presentationMicros(written, settings.frameRate)
                    if (pixels == null) {
                        encoder.queueInputBuffer(index, 0, 0, pts, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        val image = checkNotNull(encoder.getInputImage(index))
                        val planes = image.planes.map { TimelapseYuv.Plane(it.buffer, it.rowStride, it.pixelStride) }
                        TimelapseYuv.write(pixels, size.width, size.height, planes[0], planes[1], planes[2])
                        encoder.queueInputBuffer(index, 0, size.width * size.height * 3 / 2, pts, 0)
                        written += 1
                    }
                }
            }
            val out = encoder.dequeueOutputBuffer(info, TIMEOUT_US)
            when {
                out == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    track = muxer.addTrack(encoder.outputFormat)
                    muxer.start()
                }
                out >= 0 -> {
                    val data = checkNotNull(encoder.getOutputBuffer(out))
                    val config = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                    if (!config && info.size > 0 && track >= 0) {
                        data.position(info.offset).limit(info.offset + info.size)
                        muxer.writeSampleData(track, data, info)
                    }
                    encoder.releaseOutputBuffer(out, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return written
                }
            }
        }
    }
}

/** One reused frame: the shot decoded at the size its placement needs, drawn on black. */
private class TimelapseCanvas(private val size: MonitorTimelapseGeometry.Size) {
    private val frame = createBitmap(size.width, size.height)
    private val canvas = Canvas(frame)
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
    private val pixels = IntArray(size.width * size.height)

    /** The first candidate that decodes, as ARGB pixels; null when none does. */
    fun draw(candidates: List<File>, settings: MonitorTimelapseSettings): IntArray? {
        for (file in candidates) {
            val upright = uprightSize(file) ?: continue
            val rect = MonitorTimelapseGeometry.placement(upright, size, settings.framing)
            // Power-of-two sampling keeps the long edge under the limit: twice the need keeps it above.
            val need = ceil(max(rect.width, rect.height)).toInt()
            val bitmap = MonitorBitmapDecoder.decode(file, need * 2) ?: continue
            canvas.drawColor(Color.BLACK)
            canvas.drawBitmap(bitmap, null,
                RectF(rect.x.toFloat(), rect.y.toFloat(), (rect.x + rect.width).toFloat(), (rect.y + rect.height).toFloat()), paint)
            bitmap.recycle()
            frame.getPixels(pixels, 0, size.width, 0, 0, size.width, size.height)
            return pixels
        }
        return null
    }

    fun release() = frame.recycle()

    private fun uprightSize(file: File): MonitorTimelapseGeometry.Size? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        val _ = BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val turned = (MonitorBitmapDecoder.exifOrientation(file) ?: 1) in 5..8
        return if (turned) MonitorTimelapseGeometry.Size(bounds.outHeight, bounds.outWidth)
        else MonitorTimelapseGeometry.Size(bounds.outWidth, bounds.outHeight)
    }
}

/** ARGB to 4:2:0 YCbCr (BT.709, limited range), written through a codec's own plane layout. */
internal object TimelapseYuv {
    internal class Plane(val buffer: ByteBuffer, val rowStride: Int, val pixelStride: Int)

    fun luma(r: Int, g: Int, b: Int): Int = ((47 * r + 157 * g + 16 * b + 128) shr 8) + 16
    fun blueDifference(r: Int, g: Int, b: Int): Int = ((-26 * r - 86 * g + 112 * b + 128) shr 8) + 128
    fun redDifference(r: Int, g: Int, b: Int): Int = ((112 * r - 102 * g - 10 * b + 128) shr 8) + 128

    /** Each 2x2 block shares the chroma of its average colour. */
    fun write(argb: IntArray, width: Int, height: Int, y: Plane, u: Plane, v: Plane) {
        for (row in 0 until height) {
            val base = row * width
            for (column in 0 until width) {
                val pixel = argb[base + column]
                y.buffer.put(row * y.rowStride + column * y.pixelStride,
                    luma(pixel shr 16 and 0xFF, pixel shr 8 and 0xFF, pixel and 0xFF).toByte())
            }
        }
        for (row in 0 until height / 2) {
            for (column in 0 until width / 2) {
                var r = 0; var g = 0; var b = 0
                for (dy in 0..1) for (dx in 0..1) {
                    val pixel = argb[(row * 2 + dy) * width + column * 2 + dx]
                    r += pixel shr 16 and 0xFF; g += pixel shr 8 and 0xFF; b += pixel and 0xFF
                }
                r /= 4; g /= 4; b /= 4
                u.buffer.put(row * u.rowStride + column * u.pixelStride, blueDifference(r, g, b).toByte())
                v.buffer.put(row * v.rowStride + column * v.pixelStride, redDifference(r, g, b).toByte())
            }
        }
    }
}
