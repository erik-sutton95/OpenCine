package com.opencapture.opencine.relay

/**
 * What a viewer of a shared feed grades the picture with (twin of Swift `RelayViewerLookChoice`).
 * Stored by [storedValue], so those strings are persisted data: never rename them.
 */
public enum class RelayViewerLookChoice(public val storedValue: String) {
    /** The host's monitoring look: its LUT when the host has one on, no LUT when it is off. */
    FOLLOW_HOST("followHost"),
    /** No LUT on this viewer, whatever the host shows. */
    OFF("off"),
    /** This device's own LUT setting, as before the host shared its look. */
    OWN("own");

    public companion object {
        /** A director or client who joins sees what the operator sees without picking a LUT. */
        public val DEFAULT: RelayViewerLookChoice = FOLLOW_HOST

        /** The stored choice, or the default for a missing or unknown value. */
        public fun fromStored(value: String?): RelayViewerLookChoice =
            entries.firstOrNull { it.storedValue == value } ?: DEFAULT
    }
}

/** What the connected host can tell a viewer about its look. */
public enum class RelayHostLookAvailability {
    /** The host's build predates shared looks (its hello declared too low a revision). */
    UNSUPPORTED,
    /** No host hello yet, or the host shares its look but none has arrived on this connection. */
    PENDING,
    /** The host's look arrived and this viewer can render it. */
    RECEIVED,
    /** The host's look arrived but this viewer cannot render it (a cube it cannot use). */
    UNUSABLE,
}

/** Where a viewer's grade comes from. */
public enum class RelayViewerLookSource { HOST, NONE, OWN }

/**
 * The resolved grade source; [hostLookUnavailable] is true when the viewer chose to follow the
 * host but this host cannot share a look it can use, so this device's own setting applies.
 */
public data class RelayViewerLookDecision(
    public val source: RelayViewerLookSource,
    public val hostLookUnavailable: Boolean,
)

/**
 * One rule for every viewer shell (twin of Swift `RelayViewerLookPolicy`): Follow Host is the
 * default, Off and this device's own LUT are overrides. Until the host's look is known (or when it
 * can never be), a follower keeps its own setting, which is what viewers showed before hosts
 * shared their look.
 */
public object RelayViewerLookPolicy {
    /**
     * Classifies this connection's host: [hostRevision] is its hello revision (null before the
     * hello), [requiredRevision] the lowest revision that shares a look.
     */
    public fun availability(
        hostRevision: Int?, requiredRevision: Int, hasLook: Boolean, lookIsUsable: Boolean,
    ): RelayHostLookAvailability = when {
        hostRevision == null -> RelayHostLookAvailability.PENDING
        hostRevision < requiredRevision -> RelayHostLookAvailability.UNSUPPORTED
        !hasLook -> RelayHostLookAvailability.PENDING
        lookIsUsable -> RelayHostLookAvailability.RECEIVED
        else -> RelayHostLookAvailability.UNUSABLE
    }

    public fun decide(choice: RelayViewerLookChoice, host: RelayHostLookAvailability): RelayViewerLookDecision =
        when (choice) {
            RelayViewerLookChoice.OFF -> RelayViewerLookDecision(RelayViewerLookSource.NONE, false)
            RelayViewerLookChoice.OWN -> RelayViewerLookDecision(RelayViewerLookSource.OWN, false)
            RelayViewerLookChoice.FOLLOW_HOST -> when (host) {
                RelayHostLookAvailability.RECEIVED -> RelayViewerLookDecision(RelayViewerLookSource.HOST, false)
                RelayHostLookAvailability.PENDING -> RelayViewerLookDecision(RelayViewerLookSource.OWN, false)
                RelayHostLookAvailability.UNSUPPORTED, RelayHostLookAvailability.UNUSABLE ->
                    RelayViewerLookDecision(RelayViewerLookSource.OWN, true)
            }
        }
}
