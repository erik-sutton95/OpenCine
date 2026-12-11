package com.opencapture.opencine.vocabulary

/**
 * Why a camera will not start recording, in the words every app shows. A protocol decodes its own
 * reasons into these entries (Nikon: Swift `NikonRecordProhibition`); they are listed most
 * actionable first, so the first of several is the one a notice names.
 *
 * Swift twin: `RecordBlock` (OpenCineCameraVocabulary). Both read `Fixtures/record-notices.tsv`.
 */
public enum class RecordBlock(
    /** The sentence after "Not recording: ". */
    public val detail: String,
) {
    NO_CARD("No card in the camera."),
    CARD_ERROR("Card error. Check the card."),
    CARD_UNFORMATTED("Format the card in the camera."),
    CARD_WRITE_PROTECTED("The card is write-protected."),
    CARD_FULL("The card is full."),

    /** The chosen codec needs a faster card or a different card format. */
    CODEC_NEEDS_FASTER_CARD("This codec needs a CFexpress or exFAT card."),
    PHOTO_MODE("Switch the camera to video."),
    LIVE_VIEW_ZOOMED("Exit zoom on the camera."),

    /** The camera is not taking remote control of recording now. */
    REMOTE_NOT_ALLOWED("The camera does not allow remote recording now."),

    /** External-recorder sync waits with no card in the camera. */
    WAITING_FOR_RECORDER("Waiting for the external recorder, and no card."),

    /** Log output over HDMI blocks card recording from a remote host. */
    LOG_OUTPUT_ON("Turn off N-Log HDMI output on the camera."),

    /** 10-bit HDMI output at a heavy frame size blocks card recording. */
    HDMI_OVERLOAD("10-bit HDMI output at this frame size blocks card recording."),
    SEQUENCE_ERROR("The camera reported a sequence error."),
    LENS_ERROR("Lens error. Check the lens."),

    /** Clips or images from the last take are still being written. */
    STILL_WRITING("Still writing to the card."),
    ALREADY_RECORDING("The camera is already recording."),
    CAMERA_BUSY("Camera busy. Try again in a moment."),
    LIVE_VIEW_OFF("Live view is off."),
    NOT_ALLOWED_NOW("Not allowed in the camera's current mode."),

    /** The camera refused and gave no reason. */
    REFUSED("The camera refused it."),
    ;

    /** The red notice for a start this reason blocked. */
    public val notice: String get() = NOTICE_PREFIX + detail

    /**
     * False for a short-lived state (the last take still writing, a busy camera, a take already
     * running): it dims the record control but is not announced when it appears.
     */
    public val isAnnounced: Boolean
        get() = this != STILL_WRITING && this != ALREADY_RECORDING && this != CAMERA_BUSY

    public companion object {
        public const val NOTICE_PREFIX: String = "Not recording: "

        /** The reason a notice names among several: the most actionable one. */
        public fun primary(blocks: Collection<RecordBlock>): RecordBlock? = entries.firstOrNull { it in blocks }
    }
}

/** Why a running take stopped without the operator asking. Swift twin: `RecordInterruption`. */
public enum class RecordInterruption(public val detail: String) {
    /** The card could not keep up with the recording's data rate. */
    CARD_TOO_SLOW("The card is too slow."),
    CAMERA_ERROR("The camera reported an error."),
    ;

    /** The red notice for the interrupted take. */
    public val notice: String get() = NOTICE_PREFIX + detail

    public companion object {
        public const val NOTICE_PREFIX: String = "Recording stopped: "
    }
}

/**
 * How loud a monitor notice is, so the operator can tell "ISO refused" from "not rolling" without
 * reading it. Derived from the shared sentences, so a notice built from them carries its colour
 * through any note channel. Swift twin: `NoticeSeverity`.
 */
public enum class NoticeSeverity {
    /** A confirmation or hint. */
    NEUTRAL,

    /** A refused or unavailable setting (yellow). */
    WARNING,

    /** A record start that failed or a take that stopped (red). */
    FAILURE,
    ;

    public companion object {
        private val WARNING_DETAILS: List<String> =
            ControlRefusal.entries.map { it.detail } + ControlUnavailability.entries.map { it.detail }

        public fun of(notice: String): NoticeSeverity =
            when {
                notice.startsWith(RecordBlock.NOTICE_PREFIX) ||
                    notice.startsWith(RecordInterruption.NOTICE_PREFIX) -> FAILURE
                WARNING_DETAILS.any { notice.endsWith(": $it") } -> WARNING
                else -> NEUTRAL
            }
    }
}
