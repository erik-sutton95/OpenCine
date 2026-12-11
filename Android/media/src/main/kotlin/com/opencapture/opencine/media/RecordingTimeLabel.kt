package com.opencapture.opencine.media

import com.opencapture.opencine.core.ObservationOrigin

/**
 * Recording time keeps the observation's provenance on local and relayed surfaces. Under an hour
 * it reads whole minutes ("47 Min"); from an hour up it reads like the camera body's own display,
 * hours then two-digit minutes ("1h25m"). An estimate is marked "~". Swift twin:
 * `RecordingTimeLabel`; both read `Fixtures/recording-time.tsv`.
 */
public object RecordingTimeLabel {
    public fun label(minutes: Long?, origin: ObservationOrigin): String? {
        if (minutes == null || minutes < 0) return null
        val mark = if (origin == ObservationOrigin.ESTIMATED) "~" else ""
        if (minutes < 60) return "$mark$minutes Min"
        return "$mark${minutes / 60}h${(minutes % 60).toString().padStart(2, '0')}m"
    }
}
