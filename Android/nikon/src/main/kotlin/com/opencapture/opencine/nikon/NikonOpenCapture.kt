package com.opencapture.opencine.nikon

/**
 * The body's own multi-frame runs started with `InitiateOpenCaptureV` (0x9445): its focus shift
 * (#458) and its interval timer (#459). The body shoots from its menu settings; the host only
 * starts, stops and reads progress. Twin of Swift `NikonOpenCapture.swift`; both read
 * `Fixtures/nikon-open-capture.tsv`.
 */
public enum class NikonOpenCaptureSort(public val rawValue: Int, public val title: String) {
    INTERVAL_TIMER(1, "Camera interval timer"),
    FOCUS_SHIFT(2, "Camera focus shift"),
    ;

    /** What a refused `InitiateOpenCaptureV` tells the operator, keyed by the raw response code. */
    public fun refusalMessage(rawResponseCode: Int): String =
        when (rawResponseCode) {
            0x200F ->
                "$title refused. Check the camera is in photo mode with Bulb, Time, HDR, " +
                    "bracketing, pixel shift and high-speed frame capture off."
            0x200C -> "$title refused: the card is full."
            0x2013 -> "$title refused: no memory card."
            0x200E -> "$title refused: the card is write-protected."
            0xA022 -> "$title refused: the card is not formatted."
            0xA021 -> "$title refused: the card could not be read."
            0x2019 -> "$title refused: the camera is busy. Try again."
            0x2005, 0x2006 -> "$title is not available on this camera."
            else -> "$title refused (0x${"%04X".format(rawResponseCode)})."
        }
}

/** Why an open capture command did not run: the raw response code, or null without an answer. */
public class NikonOpenCaptureRefusal(public val rawResponseCode: Int?) :
    Exception("open capture refused: ${rawResponseCode ?: "no answer"}") {
    /** The notice for a refused [sort]; a missing answer reads as a lost connection. */
    public fun message(sort: NikonOpenCaptureSort): String =
        rawResponseCode?.let(sort::refusalMessage) ?: "${sort.title}: the camera did not answer."
}

/** `SpecialShootingMode` and the status dataset's condition: which run the body is in. */
public sealed interface NikonSpecialShootingMode {
    public data object Off : NikonSpecialShootingMode
    public data object IntervalTimer : NikonSpecialShootingMode
    public data object FocusShift : NikonSpecialShootingMode
    public data class Other(val rawValue: Int) : NikonSpecialShootingMode

    public companion object {
        public fun of(rawValue: Int): NikonSpecialShootingMode =
            when (rawValue) {
                0 -> Off
                1 -> IntervalTimer
                2 -> FocusShift
                else -> Other(rawValue)
            }
    }
}

/** A started run: the shots the body will take and the seconds it will take (0 for focus shift). */
public data class NikonOpenCaptureStart(
    val sort: NikonOpenCaptureSort,
    val shots: Long,
    val seconds: Long,
) {
    /** "Camera focus shift started: 20 shots." */
    val message: String
        get() {
            val count = "$shots shot${if (shots == 1L) "" else "s"}"
            val over = if (seconds > 0) " over ${duration(seconds)}" else ""
            return "${sort.title} started: $count$over."
        }

    internal companion object {
        /** "1 h 2 min 5 s", leaving out the zero parts. */
        fun duration(seconds: Long): String =
            listOf(seconds / 3600 to "h", seconds % 3600 / 60 to "min", seconds % 60 to "s")
                .filter { it.first > 0 }
                .joinToString(" ") { "${it.first} ${it.second}" }
    }
}

/** The `GetOpenCaptureInfo` state: the body's run and the shots and seconds set for the sort. */
public data class NikonOpenCaptureInfo(
    val condition: NikonSpecialShootingMode,
    val shots: Long,
    val seconds: Long,
) {
    /** Whether the body is running [sort] now. */
    public fun isRunning(sort: NikonOpenCaptureSort): Boolean =
        when (sort) {
            NikonOpenCaptureSort.INTERVAL_TIMER -> condition == NikonSpecialShootingMode.IntervalTimer
            NikonOpenCaptureSort.FOCUS_SHIFT -> condition == NikonSpecialShootingMode.FocusShift
        }

    internal companion object {
        /** Decodes the native `"<condition> <shots> <seconds>"` wire; null when malformed. */
        fun fromWire(wire: String?): NikonOpenCaptureInfo? {
            val parts = wire?.trim()?.split(" ")?.mapNotNull(String::toLongOrNull) ?: return null
            if (parts.size != 3) return null
            return NikonOpenCaptureInfo(NikonSpecialShootingMode.of(parts[0].toInt()), parts[1], parts[2])
        }
    }
}

/**
 * `OpenCaptureComplete` (0xC10F), delivered through `GetEventEx`: a run ended, also when it was
 * stopped. It arrives as a [CameraSessionEvent.Unknown]; read it with [from].
 */
public data class NikonOpenCaptureCompletion(
    /** The start's transaction ID; 0 when the run was started on the body. */
    val startTransactionId: Long,
    /** 0 finished, 1 card full, 2 buffer full, anything else another reason. */
    val endFactor: Long,
) {
    val startedOnCamera: Boolean get() = startTransactionId == 0L

    /** "Camera focus shift done." or why it stopped. */
    public fun message(sort: NikonOpenCaptureSort): String =
        when (endFactor) {
            0L -> "${sort.title} done."
            1L -> "${sort.title} stopped: the card is full."
            2L -> "${sort.title} stopped: the camera's buffer is full."
            else -> "${sort.title} stopped."
        }

    public companion object {
        public const val EVENT_CODE: Int = 0xC10F

        /** The completion [event] carries; null for every other event. */
        public fun from(event: CameraSessionEvent): NikonOpenCaptureCompletion? {
            if (event.rawEventCode != EVENT_CODE) return null
            val parameters = event.rawParameters
            return NikonOpenCaptureCompletion(
                startTransactionId = parameters.firstOrNull() ?: 0L,
                endFactor = parameters.getOrNull(1) ?: 0xFFFF_FFFFL,
            )
        }
    }
}

/**
 * `CaptureSkip` (0xC103): the body's interval timer skipped frames (p1 the count), for example
 * while the previous frame was still being written. Twin of Swift `NikonCaptureSkip`.
 */
public data class NikonCaptureSkip(val skipCount: Long) {
    /** "Camera interval timer skipped 2 frames." */
    val message: String
        get() = "${NikonOpenCaptureSort.INTERVAL_TIMER.title} skipped $skipCount frame${if (skipCount == 1L) "" else "s"}."

    public companion object {
        public const val EVENT_CODE: Int = 0xC103

        /** The skipped frames [event] reports; null for every other event. */
        public fun from(event: CameraSessionEvent): NikonCaptureSkip? {
            if (event.rawEventCode != EVENT_CODE) return null
            return NikonCaptureSkip(event.rawParameters.firstOrNull() ?: 0L)
        }
    }
}
