package com.opencapture.opencine.decoder

import android.media.MediaCodecList
import android.media.MediaFormat
import com.opencapture.opencine.media.LiveHevcCodec

internal data class DecoderComponent(val name: String, val software: Boolean)

/** Use canonical components, not aliases of a component that has already stalled. */
internal fun compatibleDecoders(format: MediaFormat): List<DecoderComponent> {
    val mime = checkNotNull(format.getString(MediaFormat.KEY_MIME))
    return MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.mapNotNull { info ->
        if (info.isEncoder || info.isAlias) return@mapNotNull null
        val supported = runCatching { info.getCapabilitiesForType(mime).isFormatSupported(format) }
        if (!supported.getOrDefault(false)) return@mapNotNull null
        DecoderComponent(info.name, info.isSoftwareOnly || LiveHevcCodec.isSoftwareName(info.name))
    }
}

/** One bounded walk per stream format. A surface swap or input epoch change invalidates
 * starvation evidence, but does not rehabilitate a component that already stalled. */
internal class DecoderRecovery {
    private var format: Triple<String, Int, Int>? = null
    private val stalled = mutableSetOf<String>()
    private var candidates = emptyList<DecoderComponent>()
    private var current: DecoderComponent? = null
    private var primed = false
    private var since: Long? = null
    private var submitted = 0
    private var outputs = 0

    fun order(
        mime: String, width: Int, height: Int, available: List<DecoderComponent>, preferred: String?,
    ): List<DecoderComponent> {
        val key = Triple(mime, width, height)
        if (format != key) {
            format = key
            stalled.clear()
        }
        val ordered = available.distinctBy { it.name }
            .sortedWith(compareBy<DecoderComponent> { it.name != preferred }.thenBy { it.software })
        // Allow one compatible software component per format, including a diagnostic preference.
        val software = ordered.firstOrNull { it.software }
        candidates = ordered.filter { (!it.software || it == software) && it.name !in stalled }
        return candidates
    }

    fun started(component: DecoderComponent) {
        // Earlier candidates failed creation, configuration or start on this format.
        stalled += candidates.takeWhile { it != component }.map { it.name }
        current = component
        outputs = 0
        invalidateEvidence()
    }

    fun invalidateEvidence() {
        primed = false
        since = null
        submitted = 0
    }

    fun submitted(now: Long, randomAccess: Boolean) {
        if (randomAccess) primed = true
        if (!primed) return
        if (since == null) since = now
        submitted++
    }

    fun output() {
        since = null
        submitted = 0
        outputs++
    }

    fun advanceIfStarved(now: Long, validSurface: Boolean, lastPresented: Long? = null): Boolean {
        val active = current ?: return false
        if (!validSurface) {
            invalidateEvidence()
            return false
        }
        val start = since ?: return false
        // Some surface codecs produce a picture without a dequeue callback.
        if (lastPresented != null && lastPresented >= start) {
            since = null
            submitted = 0
            return false
        }
        if (submitted < 2 || now - start < 2_000L) return false
        if (candidates.none { it != active && it.name !in stalled }) return false
        stalled.add(active.name)
        invalidateEvidence()
        return true
    }

    fun softwareStats(): String? = current?.takeIf { it.software }?.let {
        "software=${it.name} outputs=$outputs"
    }
}
