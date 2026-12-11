package com.opencapture.opencine.nikon

/**
 * Twin of the Swift `NikonMovieAperture`: the body refuses a movie aperture (MovieFnumber 0xD1A9)
 * write outside A and M and picks the value itself in P, S and Auto (Nikon MTP spec (ZR)).
 */
object NikonMovieAperture {
    /** Why the aperture control is greyed while the camera owns it. */
    const val CAMERA_OWNED_REASON: String = "The camera sets the aperture in this mode."

    /**
     * Whether the exposure program leaves the movie aperture to the camera. A U bank counts as its
     * saved program; an unread program, or a U bank whose program is unread, is not camera owned.
     */
    fun isCameraOwned(exposureMode: String?, userModeProgram: String?): Boolean {
        val mode = exposureMode?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        val program = (if (mode.startsWith("U")) userModeProgram else mode)?.takeIf { it.isNotEmpty() }
            ?: return false
        return program != "A" && program != "M"
    }
}
