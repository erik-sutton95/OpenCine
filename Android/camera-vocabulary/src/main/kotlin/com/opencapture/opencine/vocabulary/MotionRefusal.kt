package com.opencapture.opencine.vocabulary

/**
 * Why phone steering or a saved path cannot start, or why a run stopped by itself. Each case names
 * one thing the operator can act on. The motion panel owns the words. Swift twin: MotionRefusal.
 */
sealed class MotionRefusal(
    /** Short diagnostics token, for example `mode=FPV`. */
    val token: String,
    /** Follow is the way out, so the panel offers it. */
    val offersFollow: Boolean = false,
) {
    /** No running live view, or a recovery or a locked screen owns the session. */
    data object LiveView : MotionRefusal("liveView")

    /** Angle targets are not safe in this gimbal mode. Follow is. */
    data class Mode(val mode: GimbalMode) : MotionRefusal("mode=${mode.label}", offersFollow = true)

    /** The camera reports a gimbal mode the app does not know. */
    data object UnknownMode : MotionRefusal("unknownMode", offersFollow = true)

    /** The app changed the mode and the camera has not reported it yet. */
    data object ModeUnconfirmed : MotionRefusal("modeUnconfirmed")

    /** The camera was asked for Follow and did not report it. */
    data object FollowNotConfirmed : MotionRefusal("followNotConfirmed", offersFollow = true)

    /** The gimbal report has a layout the app cannot read as a position. */
    data object UnknownPose : MotionRefusal("unknownPose")

    /** No recent gimbal position. */
    data object NoPose : MotionRefusal("noPose")

    /** The gimbal is outside the range the phone can drive. */
    data object PastReach : MotionRefusal("pastReach")

    /** Subject tracking drives the gimbal. */
    data object SubjectTracking : MotionRefusal("subjectTracking")

    /** The stick or a waypoint move drives the gimbal. */
    data object OtherMove : MotionRefusal("otherMove")

    /** A camera turn has not settled. */
    data object Turning : MotionRefusal("turning")

    /** A zoom command is still running. */
    data object Zooming : MotionRefusal("zooming")

    /** Targets went out and the reported position did not change. */
    data object NotFollowing : MotionRefusal("notFollowing")
}
