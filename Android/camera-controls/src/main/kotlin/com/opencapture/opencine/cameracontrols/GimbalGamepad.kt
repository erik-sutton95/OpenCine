package com.opencapture.opencine.cameracontrols

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.input.InputManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import com.opencapture.opencine.appkit.OperatorHaptics
import com.opencapture.opencine.vocabulary.CamFov
import com.opencapture.opencine.vocabulary.CameraCommands
import com.opencapture.opencine.vocabulary.GamepadDpad
import com.opencapture.opencine.vocabulary.GamepadFaceButton
import com.opencapture.opencine.vocabulary.GamepadGimbalStick
import com.opencapture.opencine.vocabulary.GamepadOperatorAction
import com.opencapture.opencine.vocabulary.GamepadOperatorMap
import com.opencapture.opencine.vocabulary.GamepadShoulder
import com.opencapture.opencine.vocabulary.GimbalLimitContact
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Live-monitor gamepad: discussion #159 map. Selected stick gimbal, L2/R2 analog zoom. */
object GimbalGamepad {
    fun isJoystickMotion(event: MotionEvent): Boolean {
        val source = event.source
        return source and InputDevice.SOURCE_JOYSTICK == InputDevice.SOURCE_JOYSTICK ||
            source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD
    }

    fun isExtendedPad(device: InputDevice?): Boolean {
        if (device == null || device.isVirtual) return false
        val sources = device.sources
        return sources and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD ||
            sources and InputDevice.SOURCE_JOYSTICK == InputDevice.SOURCE_JOYSTICK
    }

    fun anyExtendedPadConnected(): Boolean =
        InputDevice.getDeviceIds().any { isExtendedPad(InputDevice.getDevice(it)) }

    internal fun remoteId(): Int? = InputDevice.getDeviceIds().firstOrNull { id ->
        val device = InputDevice.getDevice(id)
        isExtendedPad(device) && device?.hasKeys(KeyEvent.KEYCODE_BUTTON_THUMBR)?.firstOrNull() == true
    }

    fun analogLeftFrom(event: MotionEvent): Pair<Float, Float> {
        val x = event.getAxisValue(MotionEvent.AXIS_X)
        val y = -event.getAxisValue(MotionEvent.AXIS_Y)
        return x to y
    }

    fun analogRightFrom(event: MotionEvent): Pair<Float, Float> {
        val x = event.getAxisValue(MotionEvent.AXIS_Z)
        val y = -event.getAxisValue(MotionEvent.AXIS_RZ)
        return x to y
    }

    fun analogFrom(event: MotionEvent, stick: GamepadGimbalStick = GamepadGimbalStick.DEFAULT): Pair<Float, Float> {
        val left = analogLeftFrom(event)
        val right = analogRightFrom(event)
        return stick.axes(left.first, left.second, right.first, right.second)
    }

    /** Left trigger, right trigger in 0…1. DualSense L2/R2. */
    fun triggersFrom(event: MotionEvent): Pair<Float, Float> {
        val left =
            max(
                event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
                event.getAxisValue(MotionEvent.AXIS_BRAKE),
            )
        val right =
            max(
                event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
                event.getAxisValue(MotionEvent.AXIS_GAS),
            )
        return left.coerceIn(0f, 1f) to right.coerceIn(0f, 1f)
    }

    fun zoomAxisFrom(event: MotionEvent): Float {
        val (left, right) = triggersFrom(event)
        return CamFov.triggerZoomAxis(left.toDouble(), right.toDouble()).toFloat()
    }

    fun isRest(x: Float, y: Float): Boolean =
        CameraCommands.gimbalAnalogCurve(x) == 0f && CameraCommands.gimbalAnalogCurve(y) == 0f

    fun isZoomRest(y: Float): Boolean = CameraCommands.gimbalLinearThrow(y) == 0f

    fun faceButton(keyCode: Int): GamepadFaceButton? =
        when (keyCode) {
            KeyEvent.KEYCODE_BUTTON_A -> GamepadFaceButton.A
            KeyEvent.KEYCODE_BUTTON_B -> GamepadFaceButton.B
            KeyEvent.KEYCODE_BUTTON_X -> GamepadFaceButton.X
            KeyEvent.KEYCODE_BUTTON_Y -> GamepadFaceButton.Y
            else -> null
        }

    fun shoulder(keyCode: Int): GamepadShoulder? =
        when (keyCode) {
            KeyEvent.KEYCODE_BUTTON_L1 -> GamepadShoulder.LEFT
            KeyEvent.KEYCODE_BUTTON_R1 -> GamepadShoulder.RIGHT
            else -> null
        }

    fun dpad(keyCode: Int): GamepadDpad? =
        when (keyCode) {
            KeyEvent.KEYCODE_DPAD_UP -> GamepadDpad.UP
            KeyEvent.KEYCODE_DPAD_DOWN -> GamepadDpad.DOWN
            KeyEvent.KEYCODE_DPAD_LEFT -> GamepadDpad.LEFT
            KeyEvent.KEYCODE_DPAD_RIGHT -> GamepadDpad.RIGHT
            else -> null
        }

    internal fun isMotionPress(keyCode: Int, action: Int, repeatCount: Int): Boolean =
        keyCode == KeyEvent.KEYCODE_BUTTON_THUMBR && action == KeyEvent.ACTION_DOWN && repeatCount == 0

    fun actionForKey(keyCode: Int): GamepadOperatorAction? {
        faceButton(keyCode)?.let { return GamepadOperatorMap.face(it) }
        shoulder(keyCode)?.let { return GamepadOperatorMap.shoulder(it) }
        dpad(keyCode)?.let { return GamepadOperatorMap.dpad(it) }
        return null
    }

    /** AXIS_HAT: −X left, +X right, −Y up, +Y down. Neutral inside 0.5. */
    fun hatDpad(x: Float, y: Float): GamepadDpad? {
        val ax = if (abs(x) > 0.5f) x else 0f
        val ay = if (abs(y) > 0.5f) y else 0f
        if (ax == 0f && ay == 0f) return null
        return if (abs(ax) >= abs(ay)) {
            if (ax < 0f) GamepadDpad.LEFT else GamepadDpad.RIGHT
        } else {
            if (ay < 0f) GamepadDpad.UP else GamepadDpad.DOWN
        }
    }

    /** Pad motor from [InputDevice], not the phone vibrator. */
    @SuppressLint("MissingPermission")
    fun rumble(device: InputDevice?, contact: GimbalLimitContact) {
        if (contact.isEmpty) return
        val vibrator = vibrator(device) ?: return
        if (!vibrator.hasVibrator()) return
        val duration = 40L
        val amplitude = 200
        vibrator.vibrate(VibrationEffect.createOneShot(duration, amplitude))
    }

    private fun vibrator(device: InputDevice?): Vibrator? {
        if (device == null) return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            device.vibratorManager.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            device.vibrator
        }
    }
}

/** What [GimbalGamepadDriver] reads and drives; each app's model implements it over its session. */
interface GamepadHost {
    var gamepadConnected: Boolean
    val hapticsEnabled: Boolean
    val lastGimbalLimitContact: GimbalLimitContact
    val zoomReadout: Double
    val zoomColorHopPending: Boolean
    fun canDriveGimbalPad(): Boolean
    fun updateGimbalPadStick(x: Float, y: Float)
    fun endGimbalStick()
    fun presentControlNote(note: String)
    fun zoomMax(): Double
    fun updateZoomPinch(magnification: Double)
    fun endZoomPinch()
    fun handleGamepadAction(action: GamepadOperatorAction)
}

/**
 * Gamepad input for the live monitor: device listening, the selected stick, D-pad debounce and the
 * analog zoom pump. [stickPreference] reads the operator's stick choice (an app preference).
 */
class GimbalGamepadDriver(private val stickPreference: (Context) -> GamepadGimbalStick) {
    var lastDevice: InputDevice? = null
        private set
    private var appContext: Context? = null
    private var lastStick = GamepadGimbalStick.DEFAULT
    private var padActive = false
    private var zoomActive = false
    private var zoomAnchor = 1.0
    private var zoomCurrent = 1.0
    private var zoomY = 0f
    private var zoomJob: Job? = null
    private var lastZoomAt = 0L
    private var hatHeld: GamepadDpad? = null
    private var lastDpadAction: GamepadOperatorAction? = null
    private var lastDpadAt = 0L
    private var model: GamepadHost? = null
    private var inputManager: InputManager? = null
    private val zoomScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val deviceListener =
        object : InputManager.InputDeviceListener {
            override fun onInputDeviceAdded(deviceId: Int) {
                model?.let { refreshConnection(it) }
            }

            override fun onInputDeviceRemoved(deviceId: Int) {
                (model as? GimbalChromeHost)?.teachRepeat?.remoteDisconnected(deviceId)
                model?.let { refreshConnection(it) }
            }

            override fun onInputDeviceChanged(deviceId: Int) {
                model?.let { refreshConnection(it) }
            }
        }

    fun ensureListening(context: Context, model: GamepadHost) {
        this.model = model
        appContext = context.applicationContext
        lastStick = stickPreference(context)
        if (inputManager == null) {
            val im = context.applicationContext.getSystemService(InputManager::class.java)
            im.registerInputDeviceListener(deviceListener, Handler(Looper.getMainLooper()))
            inputManager = im
        }
        refreshConnection(model)
    }

    fun stopListening() {
        inputManager?.unregisterInputDeviceListener(deviceListener)
        inputManager = null
        model?.let {
            (it as? GimbalChromeHost)?.teachRepeat?.remoteDisconnected()
            noteBlocked(it)
            it.gamepadConnected = false
        }
        model = null
    }

    fun refreshConnection(model: GamepadHost) {
        val connected = GimbalGamepad.anyExtendedPadConnected()
        if (connected == model.gamepadConnected) return
        model.gamepadConnected = connected
        model.presentControlNote(
            if (connected) "Gamepad connected" else "Gamepad disconnected",
        )
        if (!connected) {
            (model as? GimbalChromeHost)?.teachRepeat?.remoteDisconnected()
            noteBlocked(model)
        }
    }

    fun onMotion(event: MotionEvent, model: GamepadHost): Boolean {
        if (!GimbalGamepad.isJoystickMotion(event)) return false
        lastDevice = event.device
        val hat = GimbalGamepad.hatDpad(
            event.getAxisValue(MotionEvent.AXIS_HAT_X),
            event.getAxisValue(MotionEvent.AXIS_HAT_Y),
        )
        if (!model.canDriveGimbalPad()) {
            noteBlocked(model)
            hatHeld = hat
            return true
        }
        if (hat != null && hat != hatHeld) {
            fireDpad(model, GamepadOperatorMap.dpad(hat))
        }
        hatHeld = hat
        val stick = appContext?.let(stickPreference) ?: GamepadGimbalStick.DEFAULT
        if (GamepadGimbalStick.restHeldMotion(lastStick, stick, padActive)) {
            restGimbalPad(model)
        }
        lastStick = stick
        val (x, y) = GimbalGamepad.analogFrom(event, stick)
        if (GimbalGamepad.isRest(x, y)) {
            if (padActive) {
                padActive = false
                model.endGimbalStick()
            }
        } else {
            padActive = true
            (model as? GimbalChromeHost)?.headTracking?.stop()
            model.updateGimbalPadStick(x, y)
        }
        zoomY = GimbalGamepad.zoomAxisFrom(event)
        if (GimbalGamepad.isZoomRest(zoomY)) {
            stopZoomPump()
            if (zoomActive) {
                zoomActive = false
                model.endZoomPinch()
            }
        } else {
            if (!zoomActive) {
                zoomAnchor = model.zoomReadout
                zoomCurrent = zoomAnchor
                zoomActive = true
            }
            startZoomPump(model)
        }
        return true
    }

    fun onKey(event: KeyEvent, model: GamepadHost): Boolean {
        if (GimbalGamepad.isMotionPress(event.keyCode, event.action, event.repeatCount)) {
            return model.canDriveGimbalPad() && GimbalGamepad.isExtendedPad(event.device) &&
                (model as? GimbalChromeHost)?.teachRepeat?.remotePress(event.deviceId) == true
        }
        val action = GimbalGamepad.actionForKey(event.keyCode) ?: return false
        lastDevice = event.device
        if (event.repeatCount != 0) return true
        if (event.action != KeyEvent.ACTION_DOWN) return true
        if (!model.canDriveGimbalPad()) return true
        if (action == GamepadOperatorAction.RECENTER || action == GamepadOperatorAction.FLIP ||
            action == GamepadOperatorAction.TRACK) (model as? GimbalChromeHost)?.headTracking?.stop()
        if (GimbalGamepad.dpad(event.keyCode) != null) {
            fireDpad(model, action)
        } else {
            model.handleGamepadAction(action)
        }
        return true
    }

    private fun fireDpad(model: GamepadHost, action: GamepadOperatorAction) {
        val now = SystemClock.elapsedRealtime()
        if (action == lastDpadAction && now - lastDpadAt < 80) return
        lastDpadAction = action
        lastDpadAt = now
        model.handleGamepadAction(action)
    }

    fun noteStickSelectionChanged(model: GamepadHost) {
        val stick = appContext?.let(stickPreference) ?: GamepadGimbalStick.DEFAULT
        if (GamepadGimbalStick.restHeldMotion(lastStick, stick, padActive)) {
            restGimbalPad(model)
        }
        lastStick = stick
    }

    private fun restGimbalPad(model: GamepadHost) {
        if (padActive) {
            padActive = false
            model.endGimbalStick()
        }
    }

    fun noteBlocked(model: GamepadHost) {
        restGimbalPad(model)
        stopZoomPump()
        if (zoomActive) {
            zoomActive = false
            model.endZoomPinch()
        }
    }

    private fun startZoomPump(model: GamepadHost) {
        if (zoomJob != null) return
        lastZoomAt = SystemClock.elapsedRealtime()
        zoomJob =
            zoomScope.launch {
                applyZoom(model, CamFov.ZOOM_STEP_INTERVAL_MS / 1000.0)
                while (true) {
                    delay(CamFov.ZOOM_STEP_INTERVAL_MS)
                    if (!zoomActive || !model.canDriveGimbalPad()) {
                        if (zoomActive) {
                            zoomActive = false
                            model.endZoomPinch()
                        }
                        stopZoomPump()
                        return@launch
                    }
                    val now = SystemClock.elapsedRealtime()
                    val dt = (now - lastZoomAt) / 1000.0
                    lastZoomAt = now
                    applyZoom(model, dt)
                }
            }
    }

    private fun applyZoom(model: GamepadHost, dt: Double) {
        if (model.zoomColorHopPending) {
            val mag = zoomCurrent / max(zoomAnchor, CamFov.MIN_FACTOR)
            model.updateZoomPinch(mag)
            return
        }
        zoomCurrent = CamFov.zoomStep(zoomCurrent, zoomY.toDouble(), dt, model.zoomMax())
        val mag = zoomCurrent / max(zoomAnchor, CamFov.MIN_FACTOR)
        model.updateZoomPinch(mag)
    }

    private fun stopZoomPump() {
        zoomJob?.cancel()
        zoomJob = null
    }

    fun pulseLimit(model: GamepadHost, haptics: OperatorHaptics) {
        if (!model.hapticsEnabled) return
        val contact = model.lastGimbalLimitContact
        haptics.limit()
        GimbalGamepad.rumble(lastDevice, contact)
    }
}
