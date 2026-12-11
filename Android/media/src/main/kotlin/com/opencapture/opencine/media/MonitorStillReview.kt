package com.opencapture.opencine.media

import java.util.Locale
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/** The shooting settings a still records, as the photo viewer's INFO panel lists them. */
public class MonitorStillExif(
    camera: String? = null,
    lens: String? = null,
    iso: Int? = null,
    exposureSeconds: Double? = null,
    aperture: Double? = null,
    exposureBias: Double? = null,
    focalLength: Double? = null,
) {
    public val camera: String? = camera?.let(::text)
    public val lens: String? = lens?.let(::text)
    public val iso: Int? = iso?.takeIf { it > 0 }
    public val exposureSeconds: Double? = exposureSeconds?.takeIf { it.isFinite() && it > 0 }
    public val aperture: Double? = aperture?.takeIf { it.isFinite() && it > 0 }
    public val exposureBias: Double? = exposureBias?.takeIf { it.isFinite() }
    public val focalLength: Double? = focalLength?.takeIf { it.isFinite() && it > 0 }

    public val isEmpty: Boolean get() = rows.isEmpty()

    /** Camera, Lens, ISO, Shutter, Aperture, Bias and Focal length, each only when recorded. */
    public val rows: List<MonitorPlaybackMetadataValue> get() = buildList {
        fun add(title: String, value: String?) { if (value != null) add(MonitorPlaybackMetadataValue(title, value)) }
        add("Camera", camera)
        add("Lens", lens)
        add("ISO", iso?.toString())
        add("Shutter", exposureSeconds?.let(::shutterLabel))
        add("Aperture", aperture?.let(::apertureLabel))
        add("Bias", exposureBias?.let(::biasLabel))
        add("Focal length", focalLength?.let(::focalLengthLabel))
    }

    override fun equals(other: Any?): Boolean = other is MonitorStillExif && rows == other.rows
    override fun hashCode(): Int = rows.hashCode()

    public companion object {
        /**
         * The camera name from the file's make and model: the model alone when it already names
         * the maker (`NIKON Z 8`), else both.
         */
        public fun cameraName(make: String?, model: String?): String? {
            val maker = make?.let(::text)
            val name = model?.let(::text) ?: return maker
            val brand = maker?.split(' ')?.firstOrNull() ?: return name
            return if (name.uppercase(Locale.ROOT).startsWith(brand.uppercase(Locale.ROOT))) name else "$maker $name"
        }

        /** `1/250 s` below 0.3 s (the nearest whole denominator), else seconds: `0.5 s`, `2 s`. */
        public fun shutterLabel(seconds: Double): String =
            if (seconds < 0.3) "1/${(1 / seconds).roundToLong()} s" else "${number(seconds)} s"

        /** `f/2.8`, `f/11`. */
        public fun apertureLabel(fNumber: Double): String = "f/${number(fNumber)}"

        /** `+0.7 EV`, `-1.3 EV`, `0 EV`, to a tenth of a stop. */
        public fun biasLabel(ev: Double): String {
            val tenths = (ev * 10).roundToLong() / 10.0
            if (tenths == 0.0) return "0 EV"
            return "${if (tenths > 0) "+" else ""}${number(tenths)} EV"
        }

        /** `50 mm`, `24.5 mm`. */
        public fun focalLengthLabel(millimetres: Double): String = "${number(millimetres)} mm"

        /** Up to one decimal, no trailing zero. */
        internal fun number(value: Double): String {
            val tenths = (value * 10).roundToLong() / 10.0
            return if (tenths == Math.rint(tenths)) tenths.toLong().toString()
            else String.format(Locale.ROOT, "%.1f", tenths)
        }

        private fun text(value: String): String? =
            value.trim { it.isWhitespace() || it.isISOControl() }.takeIf { it.isNotEmpty() }
    }
}

/** Video codec and bit rate for the clip details panel. */
public object MonitorVideoCodec {
    /**
     * The codec a track's four-character code names, with its bit depth when above 8:
     * `H.265 10-bit`, `ProRes 422 HQ`. Null for a code it does not know.
     */
    public fun label(fourCC: String, bitsPerComponent: Int? = null): String? {
        val name = when (fourCC.trim().lowercase(Locale.ROOT)) {
            "hvc1", "hev1" -> "H.265"
            "avc1", "avc3" -> "H.264"
            "apco" -> "ProRes 422 Proxy"
            "apcs" -> "ProRes 422 LT"
            "apcn" -> "ProRes 422"
            "apch" -> "ProRes 422 HQ"
            "ap4h" -> "ProRes 4444"
            "ap4x" -> "ProRes 4444 XQ"
            "aprn" -> "ProRes RAW"
            "aprh" -> "ProRes RAW HQ"
            "av01" -> "AV1"
            else -> return null
        }
        return if (bitsPerComponent != null && bitsPerComponent > 8 && !name.startsWith("ProRes")) "$name $bitsPerComponent-bit"
        else name
    }

    /**
     * The codec an Android track names by its MIME type and RFC 6381 `codecs` string, with the bit
     * depth the luma reports or, failing that, the profile the codecs string carries (HEVC Main 10,
     * AVC High 10, the AV1 depth field). Null for a type it does not know.
     */
    public fun trackLabel(mimeType: String?, codecs: String?, lumaBitDepth: Int? = null): String? {
        val tag = codecs?.substringBefore('.')?.trim()
        val fourCC = when (mimeType?.lowercase(Locale.ROOT)) {
            "video/hevc" -> "hvc1"
            "video/avc" -> "avc1"
            "video/av01" -> "av01"
            else -> tag
        } ?: return null
        val bits = lumaBitDepth?.takeIf { it in 8..16 } ?: codecs?.let(::profileBits)
        return label(fourCC, bits)
    }

    private fun profileBits(codecs: String): Int? {
        val parts = codecs.split('.')
        return when (parts.firstOrNull()?.lowercase(Locale.ROOT)) {
            "hvc1", "hev1" -> parts.getOrNull(1)?.trimStart('A', 'B', 'C')?.toIntOrNull()?.let { if (it == 2) 10 else 8 }
            "avc1", "avc3" -> parts.getOrNull(1)?.takeIf { it.length >= 2 }?.substring(0, 2)?.toIntOrNull(16)
                ?.let { if (it == 110) 10 else 8 }
            "av01" -> parts.getOrNull(3)?.toIntOrNull()
            else -> null
        }
    }

    /** The average bit rate of [bytes] over [seconds]: `150 Mbps`, `9.6 Mbps`, `850 kbps`. */
    public fun bitRateLabel(bytes: Long, seconds: Double): String? {
        if (bytes <= 0 || !seconds.isFinite() || seconds <= 0) return null
        val bitsPerSecond = bytes.toDouble() * 8 / seconds
        if (bitsPerSecond >= 1_000_000) {
            val mbps = bitsPerSecond / 1_000_000
            return if (mbps >= 100) "${mbps.roundToInt()} Mbps" else "${MonitorStillExif.number(mbps)} Mbps"
        }
        return "${(bitsPerSecond / 1_000).roundToInt()} kbps"
    }
}

