package com.opencapture.opencine.nikon

/**
 * PC camera mode, the state a Nikon body starts a host session in, against remote mode. In PC
 * camera mode a dial body keeps the controls below on its dials and refuses an app write
 * (Access_Denied); in remote mode the app owns them until the session closes
 * ([CameraSession.holdRemoteMode]).
 *
 * Kotlin twin of Swift `NikonPCCameraMode`, which keys the same per-body lists (Nikon MTP spec,
 * Remote SDK 2.1) on property codes; this one keys them on the semantic controls the shell
 * offers. Both read `Fixtures/nikon-control-refusals.tsv`.
 */
public object NikonPcCameraMode {
    /** The controls the camera named [cameraName] keeps on its dial in PC camera mode. */
    public fun dialOwnedControls(cameraName: String?): Set<CameraControl> =
        when (cameraName?.let(::modelToken)) {
            "ZF", "ZFC" -> ZF
            "Z6III", "Z5II", "Z50II" -> setOf(CameraControl.EXPOSURE_MODE)
            else -> emptySet()
        }

    /** True when [control] is set on the camera dial of [cameraName] until remote mode. */
    public fun isDialOwned(control: CameraControl, cameraName: String?): Boolean =
        control in dialOwnedControls(cameraName)

    /** Exposure program, movie and photo ISO, movie and photo shutter. */
    private val ZF: Set<CameraControl> = setOf(
        CameraControl.EXPOSURE_MODE,
        CameraControl.ISO,
        CameraControl.SHUTTER,
        CameraControl.STILL_ISO,
        CameraControl.STILL_SHUTTER,
    )

    /** Longest-token match, as Swift `ZCameraBodyGeneration.matchedToken`. */
    internal fun modelToken(raw: String): String? {
        var compact = raw.uppercase().replace("NIKON", "").replace("DSC", "")
        for ((needle, token) in USB_GENERATION_MARKS) {
            compact = compact.replace(Regex(Regex.escape(needle) + "(?![0-9])"), token)
        }
        compact = compact.filter { it.isLetterOrDigit() }
        if (compact.isEmpty()) return null
        return MODEL_TOKENS.firstOrNull { compact.contains(it) }
    }

    private val MODEL_TOKENS = listOf(
        "Z6III", "Z7III", "Z50II", "Z5II", "Z6II", "Z7II", "ZFC", "Z30", "Z50",
        "ZR", "Z8", "Z9", "ZF", "Z5", "Z6", "Z7",
    )

    private val USB_GENERATION_MARKS = listOf(
        "Z50_2" to "Z50II", "Z 50_2" to "Z50II",
        "Z7_3" to "Z7III", "Z 7_3" to "Z7III",
        "Z6_3" to "Z6III", "Z 6_3" to "Z6III",
        "Z5_2" to "Z5II", "Z 5_2" to "Z5II",
        "Z7_2" to "Z7II", "Z 7_2" to "Z7II",
        "Z6_2" to "Z6II", "Z 6_2" to "Z6II",
    )
}

/**
 * The operator-facing text of the Remote Mode offer, shared with Swift `NikonRemoteModeText`
 * (`Fixtures/nikon-control-refusals.tsv`).
 */
public object NikonRemoteModeText {
    /** Why the offer appears and what accepting it costs, shown with the refused setting. */
    public const val OFFER: String =
        "Remote Mode lets the app set it. The camera's dials stop working until you disconnect, " +
            "and leaving Remote Mode returns every setting to the dial positions."

    /** The offer's action. */
    public const val ACTION: String = "Use Remote Mode"

    /** Shown once the camera confirms remote mode. */
    public const val HELD: String = "Remote Mode on. The camera's dials are off until you disconnect."

    /** Shown when the camera refuses to change mode (busy releasing, focusing or recording). */
    public const val REFUSED: String = "The camera could not switch to Remote Mode now. Try again."
}
