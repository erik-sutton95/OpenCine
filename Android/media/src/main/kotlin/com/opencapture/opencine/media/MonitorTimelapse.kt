package com.opencapture.opencine.media

import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Which file of each shot a timelapse video is made from. Twin of the Swift `MonitorTimelapseSource`. */
public enum class MonitorTimelapseSource(public val title: String) {
    /** The camera's previews: quick, and enough for a check on set. */
    QUICK_STITCH("Quick stitch"),
    /** The full JPEG originals (a RAW frame's own JPEG when it has one). */
    ORIGINAL_JPEG("Original images"),
    /** The RAW originals, decoded on the phone. */
    RAW_ORIGINALS("RAW originals");

    /** The files of one shot in the order this source tries them: the preferred file first, then
     * the others, so a shot that lacks it still has a frame in the video. */
    public fun candidates(frame: MonitorTimelapseFrame): List<File> = when (this) {
        QUICK_STITCH -> listOf(frame.preview, frame.jpeg, frame.raw)
        ORIGINAL_JPEG -> listOf(frame.jpeg, frame.raw, frame.preview)
        RAW_ORIGINALS -> listOf(frame.raw, frame.jpeg, frame.preview)
    }.filterNotNull()
}

/** The files one shot of a sequence has on the phone. */
public data class MonitorTimelapseFrame(
    public val preview: File? = null,
    public val jpeg: File? = null,
    public val raw: File? = null,
)

public enum class MonitorTimelapseAspect(public val label: String, public val ratio: Double) {
    LANDSCAPE("16:9", 16.0 / 9.0), PORTRAIT("9:16", 9.0 / 16.0), SQUARE("1:1", 1.0)
}

public enum class MonitorTimelapseFraming {
    /** The whole image, with black bars where its shape differs. */
    FIT,
    /** The frame filled, cropping what falls outside. */
    FILL,
}

public enum class MonitorTimelapseCodec(public val label: String) { H264("H.264"), HEVC("HEVC") }

/** How a finished sequence becomes a video. Out-of-range values are brought into range. */
public class MonitorTimelapseSettings(
    /** Make the video on the phone once the sequence finishes. */
    public val createAfterCapture: Boolean = false,
    public val source: MonitorTimelapseSource = MonitorTimelapseSource.QUICK_STITCH,
    frameRate: Int = 24,
    longEdge: Int = 1920,
    public val aspect: MonitorTimelapseAspect = MonitorTimelapseAspect.LANDSCAPE,
    public val framing: MonitorTimelapseFraming = MonitorTimelapseFraming.FIT,
    public val codec: MonitorTimelapseCodec = MonitorTimelapseCodec.H264,
    bitrateMbps: Int = 20,
) {
    public val frameRate: Int = frameRate.coerceIn(FRAME_RATE_RANGE)
    /** The video's long edge in pixels, one of [LONG_EDGES]. */
    public val longEdge: Int = LONG_EDGES.minBy { abs(it - longEdge) }
    public val bitrateMbps: Int = bitrateMbps.coerceIn(BITRATE_RANGE)

    /** The video's pixel size. */
    public val outputSize: MonitorTimelapseGeometry.Size get() = MonitorTimelapseGeometry.outputSize(longEdge, aspect)
    /** Bits per second for the encoder. */
    public val bitsPerSecond: Int get() = bitrateMbps * 1_000_000

    public fun copy(
        createAfterCapture: Boolean = this.createAfterCapture, source: MonitorTimelapseSource = this.source,
        frameRate: Int = this.frameRate, longEdge: Int = this.longEdge, aspect: MonitorTimelapseAspect = this.aspect,
        framing: MonitorTimelapseFraming = this.framing, codec: MonitorTimelapseCodec = this.codec,
        bitrateMbps: Int = this.bitrateMbps,
    ): MonitorTimelapseSettings =
        MonitorTimelapseSettings(createAfterCapture, source, frameRate, longEdge, aspect, framing, codec, bitrateMbps)

    private val key get() = listOf(createAfterCapture, source, frameRate, longEdge, aspect, framing, codec, bitrateMbps)
    override fun equals(other: Any?): Boolean = other is MonitorTimelapseSettings && key == other.key
    override fun hashCode(): Int = key.hashCode()
    override fun toString(): String = "MonitorTimelapseSettings$key"

    public companion object {
        public val FRAME_RATE_RANGE: IntRange = 1..120
        public val LONG_EDGES: List<Int> = listOf(720, 1080, 1920, 3840)
        public val BITRATE_RANGE: IntRange = 1..200
    }
}

/** Frame size, placement and timing for a timelapse video. */
public object MonitorTimelapseGeometry {
    public data class Size(public val width: Int, public val height: Int)
    public data class Rect(public val x: Double, public val y: Double, public val width: Double, public val height: Double)

    /** The video size for a long edge and aspect; both sides even, as encoders need. */
    public fun outputSize(longEdge: Int, aspect: MonitorTimelapseAspect): Size {
        val long = max(2, longEdge / 2 * 2)
        val short = max(2, roundHalfUp(long / max(aspect.ratio, 1 / aspect.ratio) / 2) * 2)
        return if (aspect.ratio >= 1) Size(long, short) else Size(short, long)
    }

    /** Where an upright image of [source] size is drawn in a frame of [output] size, measured from
     * the frame's top-left: centred, the whole image inside it (fit) or covering it (fill). */
    public fun placement(source: Size, output: Size, framing: MonitorTimelapseFraming): Rect {
        if (source.width <= 0 || source.height <= 0) return Rect(0.0, 0.0, output.width.toDouble(), output.height.toDouble())
        val horizontal = output.width.toDouble() / source.width
        val vertical = output.height.toDouble() / source.height
        val scale = if (framing == MonitorTimelapseFraming.FIT) min(horizontal, vertical) else max(horizontal, vertical)
        val width = source.width * scale
        val height = source.height * scale
        return Rect((output.width - width) / 2, (output.height - height) / 2, width, height)
    }

    /** The video's length for [frames] frames at [frameRate]. */
    public fun duration(frames: Int, frameRate: Int): Double =
        if (frameRate > 0) max(0, frames).toDouble() / frameRate else 0.0

    /** Frame [index]'s presentation time in microseconds at [frameRate]. */
    public fun presentationMicros(index: Int, frameRate: Int): Long = index * 1_000_000L / max(1, frameRate)

    /** Rounds .5 away from zero, as Swift's `rounded()` does, so both platforms size alike. */
    private fun roundHalfUp(value: Double): Int = if (value >= 0) (value + 0.5).toInt() else -((-value + 0.5).toInt())
}
