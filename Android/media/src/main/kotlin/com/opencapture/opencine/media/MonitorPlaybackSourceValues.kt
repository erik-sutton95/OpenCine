package com.opencapture.opencine.media

public enum class MonitorPlaybackAvailability { ORIGINAL, PROXY, CAMERA }
public enum class MonitorPlaybackClockStyle {
    ELAPSED, ROUNDED_MINUTES_SECONDS, ELAPSED_MINUTES_SECONDS;
    /** Null leaves the established product duration formatter in control. */
    public fun timeLabel(seconds: Double): String? {
        if (this == ELAPSED) return null
        val rounded = this == ROUNDED_MINUTES_SECONDS
        val value = kotlin.math.floor(seconds + if (rounded) 0.5 else 0.0)
        if (!value.isFinite() || value < 0.0 || value >= Long.MAX_VALUE.toDouble()) return if (rounded) "00:00" else "0:00"
        val total = value.toLong()
        return String.format(java.util.Locale.ROOT, if (rounded) "%02d:%02d" else "%d:%02d", total / 60, total % 60)
    }
}

/** Ordered source facts. No UI or native lifetime is retained. */
public data class MonitorPlaybackMetadataValue(public val title: String, public val value: String)
public data class MonitorPlaybackSourceValues(
    public val availability: MonitorPlaybackAvailability? = null,
    public val progress: Double? = null,
    /** Legacy Compose presentation fraction. New native adapters use bufferedThroughSeconds. */
    public val buffered: Double? = null,
    public val colorLabel: String? = null,
    public val transfer: MonitorTransfer? = null,
    public val clipByte: Int? = null,
    public val metadata: List<MonitorPlaybackMetadataValue> = emptyList(),
    public val clockStyle: MonitorPlaybackClockStyle = MonitorPlaybackClockStyle.ELAPSED,
    /** Furthest native loaded-time-range end in source seconds; null is unknown.
     * Not a continuous-range guarantee or a downloaded byte fraction. */
    public val bufferedThroughSeconds: Double? = null,
    /** Explicit unknown sources opt out of legacy player/effect transfer fallback. */
    public val allowsSignalFallback: Boolean = true,
    /** A source condition the operator should read now (a share waiting on the camera cache). */
    public val notice: String? = null,
    /** The running cache download's speed ("42 MB/s", "Stalled"); null hides it. */
    public val transferRate: String? = null,
    /** Why this source cannot bring the clip to the player now (a camera that does not share its
     * files over the current connection). Read in place of the player's generic failure. */
    public val unavailableReason: String? = null,
) {
    /** The header line under the title: the source's notice while it has one, else the clip facts. */
    public fun headerSubtitle(facts: String): String = notice?.takeIf { it.isNotBlank() } ?: facts
    /** The failure the player shows: the source's reason while it has one, else the player's own
     * error. Null while the player has not failed, so a reason never hides a clip that plays. */
    public fun loadError(error: String?): String? {
        if (error == null) return null
        return unavailableReason?.takeIf { it.isNotBlank() } ?: error
    }
    /** Maps only an actual native temporal observation with known actual native duration. */
    public fun bufferedTemporalFraction(nativeDuration: Double?): Double? {
        val through = bufferedThroughSeconds?.takeIf { it.isFinite() && it >= 0.0 } ?: return null
        val duration = nativeDuration?.takeIf { it.isFinite() && it > 0.0 } ?: return null
        return (through / duration).coerceIn(0.0, 1.0)
    }
    public fun resolvedTransfer(fallback: () -> MonitorTransfer?): MonitorTransfer? =
        transfer ?: if (allowsSignalFallback) fallback() else null
    /** What the player shows now, without the transfer that may run beside it. */
    public val availabilityLabel: String? get() = when (availability) {
        MonitorPlaybackAvailability.ORIGINAL -> "ORIGINAL · ON PHONE"
        MonitorPlaybackAvailability.PROXY -> "PROXY"
        MonitorPlaybackAvailability.CAMERA -> "ON CAMERA"
        null -> null
    }
    /** How far the full-quality file is while the clip already plays from something smaller. Null
     * before the clip plays: the same number is then what the player is waiting for. */
    public fun savingFraction(ready: Boolean): Double? {
        if (!ready || availability == MonitorPlaybackAvailability.ORIGINAL) return null
        return progress?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)
    }
    public val sourceLabel: String? get() {
        val label = availabilityLabel ?: return null
        if (availability == MonitorPlaybackAvailability.ORIGINAL) return label
        val caption = MediaTransferRate.caption(progress, transferRate) ?: return label
        return "$label · SAVING FULL QUALITY $caption"
    }
}
