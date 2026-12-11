package com.opencapture.opencine.appkit

import android.media.ExifInterface
import com.opencapture.opencine.media.MonitorStillExif
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException

/** Reads a still's shooting settings with the platform's `ExifInterface`: JPEG, HEIF and the raw
 * formats it parses (NEF among them). The Swift twin reads with ImageIO. */
public object MonitorStillExifReader {
    /** The settings recorded in [file], or null when it carries none. */
    public fun read(file: File): MonitorStillExif? = opened { ExifInterface(file.path) }

    /** The settings recorded in [bytes], or null when they carry none. */
    public fun read(bytes: ByteArray): MonitorStillExif? = opened { ExifInterface(ByteArrayInputStream(bytes)) }

    /** The settings from EXIF attribute strings as `ExifInterface.getAttribute` gives them:
     * rationals as `1/250`, integers as text. */
    internal fun attributes(attribute: (String) -> String?): MonitorStillExif? {
        val value = MonitorStillExif(
            camera = MonitorStillExif.cameraName(attribute("Make"), attribute("Model")),
            lens = attribute("LensModel"),
            iso = (attribute("PhotographicSensitivity") ?: attribute("ISOSpeedRatings"))
                ?.substringBefore(',')?.trim()?.toIntOrNull(),
            exposureSeconds = attribute("ExposureTime")?.let(::rational),
            aperture = attribute("FNumber")?.let(::rational),
            exposureBias = attribute("ExposureBiasValue")?.let(::rational),
            focalLength = attribute("FocalLength")?.let(::rational),
        )
        return value.takeUnless { it.isEmpty }
    }

    /** `1/250`, `-2/3`, `2.8` or `28`; null for a zero denominator or text that is no number. */
    internal fun rational(text: String): Double? {
        val parts = text.trim().split('/')
        return when (parts.size) {
            1 -> parts[0].toDoubleOrNull()
            2 -> {
                val numerator = parts[0].trim().toDoubleOrNull()
                val denominator = parts[1].trim().toDoubleOrNull()?.takeIf { it != 0.0 }
                if (numerator == null || denominator == null) null else numerator / denominator
            }
            else -> null
        }?.takeIf { it.isFinite() }
    }

    private inline fun opened(open: () -> ExifInterface): MonitorStillExif? = try {
        val exif = open()
        attributes { exif.getAttribute(it) }
    } catch (_: IOException) { null } catch (_: RuntimeException) { null }
}
