package com.opencapture.opencine.appkit

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.File

/** The one bounded still decoder for gallery thumbnails and photo pages: power-of-two sampling keeps
 * the longest edge within a limit, a decode that cannot fit in memory yields no picture, and the
 * picture comes out upright. `BitmapFactory` ignores EXIF, so the decoder applies the orientation the
 * bytes record, the way the Swift twin `MediaCellImageLoader` (ImageIO with the EXIF transform) does. */
public object MonitorBitmapDecoder {
    public const val THUMBNAIL_EDGE: Int = 640
    public const val LIST_THUMBNAIL_EDGE: Int = 480
    public const val PAGE_EDGE: Int = 2_048
    /** The most pixels a full-resolution photo page decodes: 100 MB of ARGB, under the largest
     * bitmap a Compose canvas draws, so 8x zoom reaches a 24 MP frame's own pixels. */
    public const val FULL_PAGE_PIXELS: Int = 25_000_000

    /** Largest power-of-two sample that keeps both edges at or under [maxEdge]. */
    public fun sampleSize(width: Int, height: Int, maxEdge: Int): Int {
        if (width <= 0 || height <= 0 || maxEdge <= 0) return 1
        var sample = 1
        while (maxOf(width, height) / sample > maxEdge) sample *= 2
        return sample
    }

    /** Largest power-of-two sample that keeps the decoded picture at or under [maxPixels]. */
    public fun pixelSampleSize(width: Int, height: Int, maxPixels: Int): Int {
        if (width <= 0 || height <= 0 || maxPixels <= 0) return 1
        var sample = 1
        while ((width.toLong() / sample) * (height.toLong() / sample) > maxPixels) sample *= 2
        return sample
    }

    /** [file] decoded upright for a zoomable photo page: as many pixels as [maxPixels] allows, and
     * at [PAGE_EDGE] when that decode does not fit in memory. */
    public fun decodeFull(file: File, maxPixels: Int = FULL_PAGE_PIXELS, fallbackOrientation: Int? = null): Bitmap? {
        val orientation = exifOrientation(file) ?: fallbackOrientation
        val full = budgeted(maxPixels) { BitmapFactory.decodeFile(file.path, it) }
        if (full != null) {
            val upright = upright(full, orientation)
            if (upright !== full) { full.recycle(); return upright }
            // A turn that did not fit in memory leaves the sideways picture: decode smaller instead.
            if (uprightTransform(orientation) == null) return full
            full.recycle()
        }
        return decode(file, PAGE_EDGE, fallbackOrientation)
    }

    /** [file] decoded upright: by the EXIF orientation it records, else by [fallbackOrientation]
     * (1 to 8, learned elsewhere) when the file states none. */
    public fun decode(file: File, maxEdge: Int, fallbackOrientation: Int? = null): Bitmap? =
        bounded(maxEdge) { BitmapFactory.decodeFile(file.path, it) }
            ?.let { decodedUpright(it, exifOrientation(file) ?: fallbackOrientation) }

    /** [bytes] decoded upright: by the EXIF orientation they record, else by [fallbackOrientation]. */
    public fun decode(bytes: ByteArray, maxEdge: Int, fallbackOrientation: Int? = null): Bitmap? =
        bounded(maxEdge) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, it) }
            ?.let { decodedUpright(it, exifOrientation(bytes) ?: fallbackOrientation) }

    /** The EXIF orientation (1 to 8) [bytes] record; null when they state none or cannot be read. */
    public fun exifOrientation(bytes: ByteArray): Int? = orientation { ExifInterface(ByteArrayInputStream(bytes)) }

    /** The EXIF orientation (1 to 8) [file] records; null when it states none or cannot be read. */
    public fun exifOrientation(file: File): Int? = orientation { ExifInterface(file.path) }

    /** [bitmap] turned upright for EXIF [orientation]; the same bitmap when it is upright or unknown,
     * or when the turned copy does not fit in memory. */
    public fun upright(bitmap: Bitmap, orientation: Int?): Bitmap {
        val transform = uprightTransform(orientation) ?: return bitmap
        val matrix = Matrix()
        matrix.postRotate(transform.rotationDegrees.toFloat())
        if (transform.mirrored) matrix.postScale(-1f, 1f)
        return try {
            Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        } catch (_: OutOfMemoryError) { bitmap } catch (_: RuntimeException) { bitmap }
    }

    /** A fresh decode turned upright; the sideways decode is released at once. */
    private fun decodedUpright(bitmap: Bitmap, orientation: Int?): Bitmap =
        upright(bitmap, orientation).also { if (it !== bitmap) bitmap.recycle() }

    /** Clockwise rotation, then a horizontal mirror, that shows a picture stored with EXIF
     * [orientation] upright (TIFF 6.0 tag 0x0112); null for upright and unknown values. */
    internal fun uprightTransform(orientation: Int?): UprightTransform? = when (orientation) {
        2 -> UprightTransform(rotationDegrees = 0, mirrored = true)
        3 -> UprightTransform(rotationDegrees = 180, mirrored = false)
        4 -> UprightTransform(rotationDegrees = 180, mirrored = true)
        5 -> UprightTransform(rotationDegrees = 90, mirrored = true)
        6 -> UprightTransform(rotationDegrees = 90, mirrored = false)
        7 -> UprightTransform(rotationDegrees = 270, mirrored = true)
        8 -> UprightTransform(rotationDegrees = 270, mirrored = false)
        else -> null
    }

    private inline fun orientation(read: () -> ExifInterface): Int? = try {
        read().getAttributeInt(ExifInterface.TAG_ORIENTATION, 0).takeIf { it in 1..8 }
    } catch (_: java.io.IOException) { null } catch (_: RuntimeException) { null }

    private inline fun budgeted(maxPixels: Int, decode: (BitmapFactory.Options) -> Bitmap?): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        val _ = decode(bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) null
        else decode(BitmapFactory.Options().apply { inSampleSize = pixelSampleSize(bounds.outWidth, bounds.outHeight, maxPixels) })
    } catch (_: OutOfMemoryError) { null } catch (_: RuntimeException) { null }

    private inline fun bounded(maxEdge: Int, decode: (BitmapFactory.Options) -> Bitmap?): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        val _ = decode(bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) null
        else decode(BitmapFactory.Options().apply { inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight, maxEdge) })
    } catch (_: OutOfMemoryError) { null } catch (_: RuntimeException) { null }
}

/** Clockwise rotation in degrees plus a trailing horizontal mirror. */
internal data class UprightTransform(val rotationDegrees: Int, val mirrored: Boolean)
