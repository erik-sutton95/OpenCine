package com.opencapture.opencine.nikon

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.core.ISOValue
import com.opencapture.opencine.core.SessionCloseReason
import com.opencapture.opencine.core.SettingKey
import com.opencapture.opencine.core.SettingValue
import com.opencapture.opencine.vocabulary.ControlRefusal
import com.opencapture.opencine.vocabulary.RecordBlock
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.CoroutineContext
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.async
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy

/**
 * JVM-side behavior only: the native library is never present in unit tests
 * (`NikonNative.isAvailable` is false), so these cover the guard paths; the
 * wire behavior itself is tested in Swift against the fake ZR
 * (`Tests/OpenZCineAndroidFacadeTests`).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SwiftCoreCameraSessionTest {
    @Test
    fun `record stop publishes native current stop before waiting for command mutex`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        assertNull(session.focusRackConnectionOwner)
        val connecting = async { session.connect() }
        runCurrent()
        assertNull(session.focusRackConnectionOwner)
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "fixture")
        connecting.await()
        assertEquals(session.connectionOwner, session.focusRackConnectionOwner)
        session.setRecording(true)
        val entered = CountDownLatch(1)
        val stopped = CountDownLatch(1)
        bridge.controlHandler = { _, _ ->
            entered.countDown()
            check(stopped.await(5, TimeUnit.SECONDS))
            NikonNative.CONTROL_COMMAND_ACCEPTED
        }
        bridge.activeRackStopHandler = { stopped.countDown() }
        val writing = async(Dispatchers.Default) { session.applyControl(CameraControl.ISO, "1600") }
        try {
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            session.setRecording(false)
            writing.await()
            assertTrue(bridge.activeRackStops > 0)
        } finally { stopped.countDown() }
        session.disconnect()
        assertNull(session.focusRackConnectionOwner)
    }

    @Test
    fun `wire separates legacy aperture ladder from actual descriptor choices`() {
        val base = listOf("result\taccepted", "captureSelector\tvideo", "iris\tf/2.8",
            "options.iris\tf/2.8\u001Ff/4.0").joinToString("\n")
        val legacyWire = CameraPropertySnapshotWire.decode(base)
        assertTrue(legacyWire.isValid)
        val legacy = legacyWire.snapshot
        assertEquals(listOf("f/2.8", "f/4.0"), legacy.controlCapabilities.irisValues)
        assertTrue(legacy.controlCapabilities.advertisedIrisValues.isEmpty())
        assertTrue(NikonExposureSettings.descriptors(legacy).single { it.key == SettingKey.APERTURE }.domain!!.choices.isEmpty())
        val actualWire = CameraPropertySnapshotWire.decode(base + "\noptions.advertisedIris\tf/4.0")
        assertTrue(actualWire.isValid)
        val actual = actualWire.snapshot
        assertEquals(listOf("f/4.0"), actual.controlCapabilities.advertisedIrisValues)
        assertEquals(listOf(SettingValue.Aperture(4.0)), NikonExposureSettings.descriptors(actual).single { it.key == SettingKey.APERTURE }.domain!!.choices)
    }

    @Test
    fun `common observations exclude optimistic control targets and clear on disconnect`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        session.refreshProperties()
        val common = NikonOpenCineSession(session, backgroundScope)
        assertEquals(800L, session.reportedCameraProperties.value.iso)

        val writeStarted = CountDownLatch(1)
        val releaseWrite = CountDownLatch(1)
        bridge.controlHandler = { _, _ ->
            writeStarted.countDown()
            check(releaseWrite.await(5, TimeUnit.SECONDS))
            NikonNative.CONTROL_COMMAND_ACCEPTED
        }
        val writing = async(Dispatchers.Default) { session.applyControl(CameraControl.ISO, "1600") }
        try {
            assertTrue(writeStarted.await(5, TimeUnit.SECONDS))
            assertEquals(1600L, session.cameraProperties.value.iso)
            assertEquals(800L, session.reportedCameraProperties.value.iso)
            assertEquals(
                SettingValue.Iso(ISOValue.Manual(800)),
                common.refresh().value(SettingKey.ISO).value,
            )
        } finally {
            releaseWrite.countDown()
        }
        writing.await()
        // Command acceptance is not an additional property report. A later body read is the
        // sole source of the observation, including a body change after the write completed.
        assertEquals(800L, session.reportedCameraProperties.value.iso)
        bridge.propertyRefreshPayload = propertyPayload(iso = 1250)
        session.refreshProperties()
        assertEquals(1250L, session.cameraProperties.value.iso)
        assertEquals(1250L, session.reportedCameraProperties.value.iso)
        assertEquals(
            SettingValue.Iso(ISOValue.Manual(1250)),
            common.refresh().value(SettingKey.ISO).value,
        )
        session.disconnect()
        assertEquals(CameraPropertySnapshot(), session.reportedCameraProperties.value)
        assertNull(common.refresh().value(SettingKey.ISO).value)
        common.closeNow(SessionCloseReason.REQUESTED)
    }

    @Test
    fun `codec bit depths decode as whole triples and the current depth rides beside them`() {
        val rs = Char(0x1E)
        val us = Char(0x1F)
        val payload =
            listOf(
                "result\taccepted",
                "codec\tH.265 10-bit MOV",
                "codecSelection\tH.265",
                "codecBitDepth\t10-bit",
                "options.codec\tH.264${us}H.265",
                "options.codecBitDepth\t" +
                    "H.265${rs}8-bit${rs}H.265 8-bit$us" +
                    "H.265${rs}10-bit${rs}H.265 10-bit",
            ).joinToString("\n")

        val decoded = CameraPropertySnapshotWire.decode(payload)

        assertTrue(decoded.isValid)
        assertEquals("H.265", decoded.snapshot.codecSelection)
        assertEquals("10-bit", decoded.snapshot.codecBitDepth)
        assertEquals(
            listOf(
                CodecBitDepthOption("H.265", "8-bit", "H.265 8-bit"),
                CodecBitDepthOption("H.265", "10-bit", "H.265 10-bit"),
            ),
            decoded.snapshot.controlCapabilities.codecBitDepths,
        )
    }

    @Test
    fun `a truncated codec bit depth entry is dropped rather than half decoded`() {
        val rs = Char(0x1E)
        val us = Char(0x1F)
        // A depth button must always know the exact advertised label it writes; a two-field entry
        // does not, so it must not become a button.
        val payload =
            listOf(
                "result\taccepted",
                "options.codec\tH.265",
                "options.codecBitDepth\t" +
                    "H.265${rs}8-bit$us" +
                    "H.265${rs}10-bit${rs}H.265 10-bit",
            ).joinToString("\n")

        val decoded = CameraPropertySnapshotWire.decode(payload)

        assertEquals(
            listOf(CodecBitDepthOption("H.265", "10-bit", "H.265 10-bit")),
            decoded.snapshot.controlCapabilities.codecBitDepths,
        )
    }

    @Test
    fun `starts disconnected`() {
        assertEquals(
            CameraSessionState.Disconnected,
            SwiftCoreCameraSession("192.168.1.1").state.value,
        )
    }

    @Test
    fun `connect without the native core stays disconnected and does not crash`() = runTest {
        val session = SwiftCoreCameraSession("192.168.1.1")

        session.connect()

        assertEquals(CameraSessionState.Disconnected, session.state.value)
    }

    @Test
    fun `readProperty is null while disconnected`() = runTest {
        assertNull(SwiftCoreCameraSession("192.168.1.1").readProperty(NikonNative.PROP_BATTERY_LEVEL))
    }

    @Test
    fun `disconnect while disconnected is safe`() = runTest {
        val session = SwiftCoreCameraSession("192.168.1.1")

        session.disconnect()

        assertEquals(CameraSessionState.Disconnected, session.state.value)
    }

    @Test
    fun `cancelling a connection tears down native work and ignores its late callback`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        val connecting = async { session.connect() }
        runCurrent()
        connecting.cancelAndJoin()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")

        assertEquals(1, bridge.disconnects)
        assertEquals(CameraSessionState.Disconnected, session.state.value)
    }

    @Test
    fun `retry accepts only the current connection callback`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val first = async { session.connect() }
        runCurrent()
        first.cancelAndJoin()

        val second = async { session.connect() }
        runCurrent()
        bridge.listeners.first().onConnected("Old", "NIKON ZR", "old")
        assertEquals(CameraSessionState.Connecting, session.state.value)

        bridge.listeners.last().onConnected("ZR", "NIKON ZR", "6001234")
        second.await()

        assertEquals(
            CameraSessionState.Connected(CameraIdentity("ZR", "NIKON ZR", "6001234")),
            session.state.value,
        )
    }

    @Test
    fun `first pair passes its direct strategy and stable initiator identity to Swift`() = runTest {
        val bridge = FakeBridge()
        val initiatorGuid = ByteArray(16) { index -> index.toByte() }
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                connectionStrategy = PtpIpConnectionStrategy.FIRST_TIME_PAIRING,
                initiatorGuid = initiatorGuid,
            )

        val connecting = async { session.connect() }
        runCurrent()

        assertEquals(
            PtpIpConnectionStrategy.FIRST_TIME_PAIRING,
            bridge.ptpIpConnects.single().connectionStrategy,
        )
        assertContentEquals(initiatorGuid, bridge.ptpIpConnects.single().initiatorGuid)
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
    }

    @Test
    fun `pairing progress does not collapse an accepted Nikon challenge into a handshake`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        val connecting = async { session.connect() }
        runCurrent()
        val listener = bridge.listeners.single()

        listener.onPhase("pairing", "")
        assertEquals(
            CameraConnectionProgress(CameraConnectionPhase.PAIRING),
            session.connectionProgress.value,
        )
        listener.onPhase("confirmOnCamera", "123456")
        assertEquals(
            CameraConnectionProgress(CameraConnectionPhase.CONFIRM_ON_CAMERA, "123456"),
            session.connectionProgress.value,
        )

        listener.onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        assertEquals(
            CameraConnectionProgress(CameraConnectionPhase.CONNECTED, "ZR"),
            session.connectionProgress.value,
        )
    }

    @Test
    fun `the dial's body wake reaches the progress as a waiting step, then the handshake`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        val connecting = async { session.connect() }
        runCurrent()
        val listener = bridge.listeners.single()

        listener.onPhase("discovering", NikonBodyWake.wakingMessage(""))
        assertEquals(
            CameraConnectionProgress(CameraConnectionPhase.DISCOVERING, NikonBodyWake.wakingMessage("")),
            session.connectionProgress.value,
        )
        listener.onPhase("handshaking", "")
        assertEquals(CameraConnectionProgress(CameraConnectionPhase.HANDSHAKING), session.connectionProgress.value)

        listener.onFailed(CameraConnectionFailure.CAMERA_SILENT.wireCode, NikonBodyWake.silentMessage(""))
        connecting.await()
        assertEquals(CameraConnectionFailure.CAMERA_SILENT, session.connectionProgress.value.failure)
    }

    @Test
    fun `a typed Swift failure reaches the connection progress beside its message`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onFailed(CameraConnectionFailure.REJECTED_INITIATOR.wireCode, "Camera says no.")
        connecting.await()

        assertEquals(
            CameraConnectionProgress(
                CameraConnectionPhase.FAILED,
                "Camera says no.",
                CameraConnectionFailure.REJECTED_INITIATOR,
            ),
            session.connectionProgress.value,
        )
    }

    @Test
    fun `USB connection hands only a raw transport to the Swift bridge and cancellation cleans it up`() =
        runTest {
            val bridge = FakeBridge()
            val transport = FakeUsbTransport()
            val session =
                SwiftCoreCameraSession(
                    host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                    phaseLogger = { _, _ -> },
                    core = bridge,
                    usbTransport = transport,
                    cameraNameHint = "Nikon USB camera",
                )

            val connecting = async { session.connect() }
            runCurrent()

            assertEquals(emptyList(), bridge.hostConnects)
            assertEquals(1, bridge.usbConnects.size)
            assertTrue(bridge.usbConnects.single().transport === transport)
            assertEquals("Nikon USB camera", bridge.usbConnects.single().cameraNameHint)

            connecting.cancelAndJoin()

            assertEquals(1, bridge.disconnects)
            assertTrue(transport.isClosed())
            assertEquals(CameraSessionState.Disconnected, session.state.value)
        }

    @Test
    fun `cancelling USB attempt A cannot close newer retry B`() = runTest {
        val bridge = FakeBridge()
        val transportA = FakeUsbTransport()
        val transportB = FakeUsbTransport()
        val first = usbSession(bridge, transportA)
        val second = usbSession(bridge, transportB)
        val disconnectStarted = CountDownLatch(1)
        val releaseDisconnect = CountDownLatch(1)

        val connectingA = async { first.connect() }
        runCurrent()
        val ownerA = bridge.usbConnects.single().connectionOwner
        bridge.disconnectHandler = { owner ->
            if (owner == ownerA) {
                disconnectStarted.countDown()
                check(releaseDisconnect.await(5, TimeUnit.SECONDS))
            }
        }

        connectingA.cancel()
        runCurrent()
        assertTrue(disconnectStarted.await(5, TimeUnit.SECONDS))

        val connectingB = async { second.connect() }
        runCurrent()
        bridge.listeners.last().onConnected("ZR", "NIKON ZR", "6001234")
        connectingB.await()

        releaseDisconnect.countDown()
        connectingA.cancelAndJoin()

        assertEquals(listOf(ownerA), bridge.disconnectOwners)
        assertTrue(transportA.isClosed())
        assertFalse(transportB.isClosed())
        assertEquals(
            CameraSessionState.Connected(CameraIdentity("ZR", "NIKON ZR", "6001234")),
            second.state.value,
        )
    }

    @Test
    fun `recording control uses the current Swift session after connection`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        session.setRecording(true)

        assertEquals(
            listOf(bridge.ptpIpConnects.single().connectionOwner to true),
            bridge.recordingRequests,
        )
        assertEquals(CameraRecordingState.RECORDING, session.recordingState.value)
    }

    @Test
    fun `a refused start says why and the next accepted start clears it`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        bridge.recordingResult = NikonNative.RECORDING_COMMAND_REJECTED
        bridge.refusalWire = "stillWriting,cardFull"

        val refused = assertFailsWith<CameraRecordingException.Refused> { session.setRecording(true) }

        assertEquals(listOf(RecordBlock.STILL_WRITING, RecordBlock.CARD_FULL), refused.blocks)
        assertEquals("Not recording: The card is full.", refused.message)
        assertEquals(refused.blocks, session.recordRefusal)
        assertEquals(CameraRecordingState.STANDBY, session.recordingState.value)

        bridge.recordingResult = NikonNative.RECORDING_COMMAND_ACCEPTED
        session.setRecording(true)
        assertEquals(emptyList(), session.recordRefusal)
    }

    @Test
    fun `a refused start without a reason stays a plain rejection`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        bridge.recordingResult = NikonNative.RECORDING_COMMAND_REJECTED
        bridge.refusalWire = "none"

        assertFailsWith<CameraRecordingException.CommandRejected> { session.setRecording(true) }
        assertEquals(emptyList(), session.recordRefusal)
    }

    @Test
    fun `capability scan is null while disconnected`() = runTest {
        assertNull(SwiftCoreCameraSession("192.168.1.1").capabilityScan(recording = false))
    }

    @Test
    fun `capability scan reaches this session's owner with the recording state`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        val owner = bridge.ptpIpConnects.single().connectionOwner
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        assertEquals("OpenCine Nikon capability scan v1", session.capabilityScan(recording = true))
        assertEquals(listOf(owner to true), bridge.capabilityScans)
    }

    @Test
    fun `every session-scoped facade call is addressed to this session's own owner`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        val owner = bridge.ptpIpConnects.single().connectionOwner
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        session.refreshProperties()
        session.readProperty(NikonNative.PROP_BATTERY_LEVEL)
        session.setRecording(true)
        session.applyControl(CameraControl.ISO, "800")
        session.initiateStillCapture(preserveFocus = false)
        session.pollStillRelease()
        session.terminateStillCapture()
        session.setStillBurstBracket(true)
        session.mfDrive(towardNear = true, pulses = 4)
        session.changeAfArea(CameraFocusPoint(10, 20))
        session.resetFocusPoint()
        session.seedInstantReviewBaseline()
        session.resolveNewestStillHandle()
        session.stillThumbnail(7)
        session.stillFullImage(7)
        session.cancelStillImageFetch()
        session.setStillRating(7, 3)
        val feed = launch(Dispatchers.Default) { session.liveFrames.frames.collect {} }
        assertTrue(bridge.liveViewStarted.await(5, TimeUnit.SECONDS))
        feed.cancel()
        assertTrue(bridge.liveViewStopped.await(5, TimeUnit.SECONDS))

        assertEquals(
            setOf(
                "startEventStream", "latestRoundTripMilliseconds", "refreshPropertySnapshot",
                "readProperty", "setRecording", "applyControl", "initiateStillCapture",
                "pollStillRelease", "terminateStillCapture", "setStillBurstBracket", "mfDrive",
                "changeAfArea", "resetFocusPoint", "seedStillReviewBaseline",
                "resolveNewestStillHandle", "stillThumbnail", "stillImage", "cancelStillImage",
                "setObjectRating", "configureLiveView", "startLiveView", "stopLiveView",
            ),
            bridge.ownedCalls().map { it.first }.toSet(),
        )
        assertEquals(setOf(owner), bridge.ownedCalls().map { it.second }.toSet())
    }

    @Test
    fun `open capture answers decode into starts, refusals and the body's run state`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        val owner = bridge.ptpIpConnects.single().connectionOwner
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.openCaptureStartAnswer = (90L shl 32) or 9L
        assertEquals(
            NikonOpenCaptureStart(NikonOpenCaptureSort.INTERVAL_TIMER, 9, 90),
            session.startOpenCapture(NikonOpenCaptureSort.INTERVAL_TIMER),
        )
        bridge.openCaptureStartAnswer = -(0x10000L + 0x200F)
        val refused =
            assertFailsWith<NikonOpenCaptureRefusal> {
                session.startOpenCapture(NikonOpenCaptureSort.FOCUS_SHIFT)
            }
        assertEquals(0x200F, refused.rawResponseCode)
        bridge.openCaptureStartAnswer = -3L
        assertNull(
            assertFailsWith<NikonOpenCaptureRefusal> {
                session.startOpenCapture(NikonOpenCaptureSort.FOCUS_SHIFT)
            }.rawResponseCode,
        )

        session.stopOpenCapture()
        bridge.openCaptureStopAnswer = 0x200F
        assertEquals(
            0x200F,
            assertFailsWith<NikonOpenCaptureRefusal> { session.stopOpenCapture() }.rawResponseCode,
        )

        val info = session.openCaptureInfo(NikonOpenCaptureSort.FOCUS_SHIFT)
        assertEquals(NikonOpenCaptureInfo(NikonSpecialShootingMode.FocusShift, 20, 0), info)
        bridge.openCaptureInfoAnswer = null
        assertNull(session.openCaptureInfo(NikonOpenCaptureSort.FOCUS_SHIFT))

        assertEquals(listOf(1, 2, 2, 2, 2), bridge.openCaptureSorts)
        assertEquals(setOf(owner), bridge.ownedCalls().map { it.second }.toSet())
    }

    @Test
    fun `two cameras on one facade never receive each other's commands`() = runTest {
        // Production shares one process-wide facade between every multicam tile.
        val bridge = FakeBridge()
        val cameraA = quietSession(bridge)
        val cameraB = quietSession(bridge)
        val connectingA = async { cameraA.connect() }
        runCurrent()
        val ownerA = bridge.ptpIpConnects.last().connectionOwner
        bridge.listeners.last().onConnected("A CAM", "NIKON ZR", "1")
        connectingA.await()
        // B connects last, which is exactly what the old "current session" routing favored.
        val connectingB = async { cameraB.connect() }
        runCurrent()
        val ownerB = bridge.ptpIpConnects.last().connectionOwner
        bridge.listeners.last().onConnected("B CAM", "NIKON ZR", "2")
        connectingB.await()
        assertTrue(ownerA != ownerB)

        cameraA.refreshProperties()
        cameraA.applyControl(CameraControl.WHITE_BALANCE, "5600K")
        cameraB.applyControl(CameraControl.ISO, "1600")
        cameraB.setRecording(true)

        assertEquals(setOf(ownerA, ownerB), bridge.ownersOf("applyControl"))
        assertEquals(
            listOf(CameraControl.WHITE_BALANCE to "5600K", CameraControl.ISO to "1600"),
            bridge.controlRequests,
        )
        assertEquals(setOf(ownerA), bridge.ownersOf("refreshPropertySnapshot"))
        assertEquals(listOf(ownerB to true), bridge.recordingRequests)
        assertEquals(setOf(ownerA, ownerB), bridge.ownersOf("startEventStream"))

        // A leaves; B's next write still addresses B only, never A's stale owner.
        cameraA.disconnect()
        val beforeB = bridge.ownedCalls().size
        cameraB.applyControl(CameraControl.ISO, "3200")
        assertEquals(
            setOf(ownerB),
            bridge.ownedCalls().drop(beforeB).map { it.second }.toSet(),
        )
        assertEquals(listOf(ownerA), bridge.disconnectOwners)
    }

    @Test
    fun `camera control passes only a typed selector and human readable label`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        session.applyControl(CameraControl.WHITE_BALANCE, "5600K")

        assertEquals(listOf(CameraControl.WHITE_BALANCE to "5600K"), bridge.controlRequests)
    }

    @Test
    fun `camera control maps native failures to typed exceptions`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.controlResult = NikonNative.CONTROL_COMMAND_MEDIA_BUSY
        assertControlFailure(session, CameraControlException.MediaBusy)

        bridge.controlResult = NikonNative.CONTROL_COMMAND_NO_SESSION
        assertControlFailure(session, CameraControlException.NotConnected)

        bridge.controlResult = NikonNative.CONTROL_COMMAND_UNSUPPORTED
        assertControlFailure(session, CameraControlException.UnsupportedSelection)

        bridge.controlResult = NikonNative.CONTROL_COMMAND_REJECTED
        assertControlFailure(session, CameraControlException.CommandRejected)

        bridge.roundTripMilliseconds = 13.75
        bridge.controlResult = NikonNative.CONTROL_COMMAND_READBACK_MISMATCH
        assertControlFailure(session, CameraControlException.ReadbackMismatch)
        assertEquals(13.75, session.latestCommandRoundTripMilliseconds.value)

        bridge.controlResult = NikonNative.CONTROL_COMMAND_TRANSPORT_FAILED
        assertControlFailure(session, CameraControlException.TransportFailed)

        // The camera's own refusals carry the shared reason, so busy never reads as locked.
        for ((result, refusal) in listOf(
            NikonNative.CONTROL_COMMAND_REFUSED_BUSY to ControlRefusal.CAMERA_BUSY,
            NikonNative.CONTROL_COMMAND_REFUSED_NOT_ALLOWED to ControlRefusal.NOT_ALLOWED_NOW,
            NikonNative.CONTROL_COMMAND_REFUSED_CONTROL_LOCKED to ControlRefusal.CONTROL_LOCKED,
            NikonNative.CONTROL_COMMAND_REFUSED_VALUE to ControlRefusal.VALUE_NOT_ACCEPTED,
            NikonNative.CONTROL_COMMAND_REFUSED_UNSUPPORTED to ControlRefusal.NOT_SUPPORTED,
            NikonNative.CONTROL_COMMAND_REFUSED_DIAL_OWNED to ControlRefusal.SET_ON_CAMERA_DIAL,
        )) {
            bridge.controlResult = result
            assertControlFailure(session, CameraControlException.Refused(refusal))
        }
        assertEquals(ControlRefusal.NOT_APPLIED.detail, CameraControlException.ReadbackMismatch.message)
    }

    @Test
    fun `remote mode hold reports the camera's refusal and its acceptance`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        assertFailsWith<CameraControlException.NotConnected> { session.holdRemoteMode() }
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("Z f", "NIKON Z f", "6001234")
        connecting.await()

        bridge.remoteModeResult = NikonNative.CONTROL_COMMAND_REFUSED_BUSY
        assertEquals(
            CameraControlException.Refused(ControlRefusal.CAMERA_BUSY),
            assertFailsWith<CameraControlException.Refused> { session.holdRemoteMode() },
        )
        bridge.remoteModeResult = NikonNative.CONTROL_COMMAND_ACCEPTED
        session.holdRemoteMode()
        assertEquals(2, bridge.remoteModeHolds)
    }

    @Test
    fun `session publishes native RTT and clears it during disconnect`() = runTest {
        val bridge = FakeBridge().apply { roundTripMilliseconds = 7.25 }
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                automaticallyRefreshProperties = false,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        assertEquals(7.25, session.latestCommandRoundTripMilliseconds.value)

        bridge.roundTripMilliseconds = 11.5
        session.applyControl(CameraControl.ISO, "800")
        assertEquals(11.5, session.latestCommandRoundTripMilliseconds.value)

        session.disconnect()
        assertNull(session.latestCommandRoundTripMilliseconds.value)
    }

    /** A5-04: the header timecode rides the existing pump and is never a frozen counter. */
    @Test
    fun `live header timecode publishes while connected and clears on disconnect`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        val feed = launch(Dispatchers.Default) { session.liveFrames.frames.collect {} }
        assertTrue(bridge.liveViewStarted.await(5, TimeUnit.SECONDS))
        val live = checkNotNull(bridge.liveListener)
        fun header(on: Boolean, frame: Int, hour: Int = 1, minute: Int = 2, second: Int = 3) =
            live.onFrameWithFullMetadata(
                jpeg = byteArrayOf(1), timestampNanos = frame.toLong(), isRecording = false,
                leftLevelDb = -60.0, leftPeakDb = -60.0, rightLevelDb = -60.0, rightPeakDb = -60.0,
                hasAudioLevels = false, hasFocus = false, focusCoordinateWidth = 0,
                focusCoordinateHeight = 0, focusResult = 0, subjectDetectionActive = false,
                trackingAFActive = false, selectedBoxIndex = -1, focusBoxes = intArrayOf(),
                hasLevel = false, levelRollDegrees = 0.0, levelPitchDegrees = 0.0, levelYawDegrees = 0.0,
                timecodeOn = on, timecodeHour = hour, timecodeMinute = minute, timecodeSecond = second,
                timecodeFrame = frame,
            )
        assertNull(session.liveTimecode.value)

        header(on = true, frame = 17)
        assertEquals(CameraTimecode(1, 2, 3, frames = 17), session.liveTimecode.value)
        header(on = true, frame = 18)
        assertEquals(CameraTimecode(1, 2, 3, frames = 18), session.liveTimecode.value)
        header(on = false, frame = 19)
        assertNull(session.liveTimecode.value, "an off header with digits is unknown")
        header(on = true, frame = 20)
        live.onFrame(byteArrayOf(1), 21L, false)
        assertNull(session.liveTimecode.value, "a frame without a header timecode is unknown")
        header(on = false, frame = 0, hour = 0, minute = 0, second = 0)
        assertNull(session.liveTimecode.value, "an off 00:00:00:00 header is unknown")
        header(on = true, frame = 22)
        assertEquals(CameraTimecode(1, 2, 3, frames = 22), session.liveTimecode.value)

        session.disconnect()
        assertNull(session.liveTimecode.value)
        header(on = true, frame = 23)
        assertNull(session.liveTimecode.value, "a late header after disconnect is ignored")
        feed.cancel()
    }

    @Test
    fun `camera control rejects a disconnected session before native work`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        assertControlFailure(session, CameraControlException.NotConnected)

        assertEquals(emptyList(), bridge.controlRequests)
    }

    @Test
    fun `camera control serializes with disconnect`() = runTest {
        val bridge = FakeBridge()
        // Auto-refresh would bootstrap on Dispatchers.Default and contend for
        // cameraCommandMutex; this test only exercises applyControl↔disconnect
        // serialization, so keep that unrelated poller out of the mutex.
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                automaticallyRefreshProperties = false,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val controlStarted = CountDownLatch(1)
        val releaseControl = CountDownLatch(1)
        bridge.controlHandler = { _, _ ->
            controlStarted.countDown()
            check(releaseControl.await(5, TimeUnit.SECONDS))
            NikonNative.CONTROL_COMMAND_ACCEPTED
        }
        // The blocked command must hold the mutex on a real thread so the
        // wall-clock controlStarted.await below cannot deadlock the single test
        // scheduler that the parked disconnect later needs pumped.
        val controlling =
            async(Dispatchers.Default) { session.applyControl(CameraControl.ISO, "800") }
        try {
            assertTrue(controlStarted.await(5, TimeUnit.SECONDS))
            val disconnecting = async { session.disconnect() }
            runCurrent()

            assertEquals(0, bridge.disconnects)

            releaseControl.countDown()
            controlling.await()
            disconnecting.await()
        } finally {
            releaseControl.countDown()
        }

        assertEquals(1, bridge.disconnects)
    }

    @Test
    fun `focus commands pass typed coordinates and reset through the Swift bridge`() = runTest {
        val bridge = FakeBridge()
        val session = connectedSession(bridge)

        assertTrue(session.changeAfArea(CameraFocusPoint(3_024, 1_700)))
        session.resetFocusPoint()

        assertEquals(listOf(CameraFocusPoint(3_024, 1_700)), bridge.focusRequests)
        assertEquals(1, bridge.focusResetRequests)
    }

    @Test
    fun `every tap carries the operator's touch focus style, Auto until one is set`() = runTest {
        val bridge = FakeBridge()
        val session = connectedSession(bridge)

        session.changeAfArea(CameraFocusPoint(10, 20))
        session.setTouchFocusStyle(TouchFocusStyle.CINEMATIC)
        session.changeAfArea(CameraFocusPoint(30, 40))
        session.setTouchFocusStyle(TouchFocusStyle.INSTANT)
        session.changeAfArea(CameraFocusPoint(50, 60))

        assertEquals(
            listOf(TouchFocusStyle.AUTO, TouchFocusStyle.CINEMATIC, TouchFocusStyle.INSTANT),
            bridge.focusStyles,
        )
    }

    @Test
    fun `a focus pull names its own style without changing the operator's`() = runTest {
        val bridge = FakeBridge()
        val session = connectedSession(bridge)
        session.setTouchFocusStyle(TouchFocusStyle.INSTANT)

        session.changeAfArea(CameraFocusPoint(10, 20), TouchFocusStyle.CINEMATIC)
        session.changeAfArea(CameraFocusPoint(30, 40))

        assertEquals(listOf(TouchFocusStyle.CINEMATIC, TouchFocusStyle.INSTANT), bridge.focusStyles)
    }

    @Test
    fun `focus commands map every native result to a typed exception`() = runTest {
        val bridge = FakeBridge()
        val session = connectedSession(bridge)

        val cases =
            listOf(
                NikonNative.FOCUS_COMMAND_NO_SESSION to CameraFocusException.NotConnected,
                NikonNative.FOCUS_COMMAND_MEDIA_BUSY to CameraFocusException.MediaBusy,
                NikonNative.FOCUS_COMMAND_UNAVAILABLE to CameraFocusException.Unavailable,
                NikonNative.FOCUS_COMMAND_REJECTED to CameraFocusException.CommandRejected,
                NikonNative.FOCUS_COMMAND_TRANSPORT_FAILED to CameraFocusException.TransportFailed,
                99 to CameraFocusException.TransportFailed,
            )
        for ((result, expected) in cases) {
            bridge.focusResult = result
            assertEquals(
                expected,
                assertFailsWith<CameraFocusException> {
                    session.changeAfArea(CameraFocusPoint(10, 20))
                },
            )
        }

        bridge.focusResult = NikonNative.FOCUS_COMMAND_ACCEPTED
        bridge.focusResetResult = NikonNative.FOCUS_COMMAND_MEDIA_BUSY
        assertEquals(
            CameraFocusException.MediaBusy,
            assertFailsWith<CameraFocusException> { session.resetFocusPoint() },
        )

        bridge.available = false
        assertEquals(
            CameraFocusException.CoreUnavailable,
            assertFailsWith<CameraFocusException> {
                session.changeAfArea(CameraFocusPoint(10, 20))
            },
        )
    }

    @Test
    fun `focus command rejects a disconnected session before native work`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)

        assertEquals(
            CameraFocusException.NotConnected,
            assertFailsWith<CameraFocusException> {
                session.changeAfArea(CameraFocusPoint(10, 20))
            },
        )
        assertEquals(emptyList(), bridge.focusRequests)
    }

    @Test
    fun `focus waiters are latest wins while an accepted native request finishes`() = runTest {
        val bridge = FakeBridge()
        val session = connectedSession(bridge)
        val firstStarted = CountDownLatch(1)
        val releaseFirst = CountDownLatch(1)
        bridge.focusHandler = { point ->
            if (point == CameraFocusPoint(100, 100)) {
                firstStarted.countDown()
                check(releaseFirst.await(5, TimeUnit.SECONDS))
            }
            NikonNative.FOCUS_COMMAND_ACCEPTED
        }

        val first = async(Dispatchers.Default) { session.changeAfArea(CameraFocusPoint(100, 100)) }
        try {
            assertTrue(firstStarted.await(5, TimeUnit.SECONDS))
            val stale = async { session.changeAfArea(CameraFocusPoint(200, 200)) }
            runCurrent()
            val latest = async { session.changeAfArea(CameraFocusPoint(300, 300)) }
            runCurrent()

            releaseFirst.countDown()
            assertTrue(first.await())
            assertFalse(stale.await())
            assertTrue(latest.await())
        } finally {
            releaseFirst.countDown()
        }

        assertEquals(
            listOf(CameraFocusPoint(100, 100), CameraFocusPoint(300, 300)),
            bridge.focusRequests,
        )
    }

    /**
     * OPENZCINE-IOS-1V: a Z 6 (first generation) has no record state in its 512-byte header. Its
     * frames must not report standby mid-take, or the next press starts instead of stopping;
     * the camera's OK to the record command (or a record event) is what reports the take.
     */
    @Test
    fun `a first-generation body's record state comes from its record command, not its header`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("Z 6", "NIKON Z 6", "6001234")
        connecting.await()
        val feed = launch(Dispatchers.Default) { session.liveFrames.frames.collect {} }
        assertTrue(bridge.liveViewStarted.await(5, TimeUnit.SECONDS))
        val live = checkNotNull(bridge.liveListener)
        fun gen1Frame(timestamp: Long) {
            live.onHeaderValidity(hasRecordState = false, hasTimecode = false)
            live.onFrame(byteArrayOf(1), timestamp, false)
        }

        gen1Frame(1L)
        assertNull(session.reportedRecording.value, "a header without record state is not standby")

        session.setRecording(true)
        assertEquals(true, session.reportedRecording.value, "the camera's OK reports the take")
        gen1Frame(2L)
        assertEquals(true, session.reportedRecording.value)
        assertEquals(CameraRecordingState.RECORDING, session.recordingState.value)

        // The body stops on its own: its record event is the report.
        bridge.eventListeners.single().onEvent(0xC108, 11, longArrayOf())
        assertEquals(false, session.reportedRecording.value)
        gen1Frame(3L)
        assertEquals(false, session.reportedRecording.value)
        assertEquals(CameraRecordingState.STANDBY, session.recordingState.value)
        feed.cancel()
    }

    @Test
    fun `camera events preserve raw property data and authoritatively update recording`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val propertyEvent = async { session.events.first() }
        runCurrent()
        bridge.eventListeners.single().onEvent(
            0x4006,
            9,
            longArrayOf(0xD0A4, -1),
        )

        assertEquals(
            CameraSessionEvent.PropertyChanged(
                rawEventCode = 0x4006,
                transactionId = 9,
                rawParameters = listOf(0xD0A4, 0xFFFF_FFFFL),
                propertyCode = 0xD0A4,
            ),
            propertyEvent.await(),
        )

        bridge.eventListeners.single().onEvent(0xC10A, 10, longArrayOf())

        assertEquals(CameraRecordingState.RECORDING, session.recordingState.value)
    }

    @Test
    fun `body-fired ObjectAdded surfaces as a still-capture-completed event`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val captureEvent = async { session.events.first() }
        runCurrent()
        // Nikon delivers a body-fired still through the GetEventEx poll as ObjectAdded (0x4002);
        // the shell must treat it as a completed still capture, exactly like CaptureComplete, so
        // the monitor's body-capture sync (pulse + instant review) fires.
        bridge.eventListeners.single().onEvent(0x4002, 7, longArrayOf(0x0001_0042))

        assertEquals(
            CameraSessionEvent.StillCaptureCompleted(
                rawEventCode = 0x4002,
                transactionId = 7,
                rawParameters = listOf(0x0001_0042),
            ),
            captureEvent.await(),
        )
    }

    @Test
    fun `late camera event after disconnect is ignored`() = runTest {
        val bridge = FakeBridge()
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        session.disconnect()
        bridge.eventListeners.single().onEvent(0xC10A, 10, longArrayOf())

        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(CameraRecordingState.STANDBY, session.recordingState.value)
    }

    @Test
    fun `PTP-IP event channel end tears the session down for one clean reconnect`() = runTest {
        // The drain has no re-open path, and a session that stops answering the body's
        // liveness probes gets CLOSED BY THE BODY 30-120 s later as an unexplained drop;
        // so a dead event channel is link death now (iOS `recoverFromEndedEventChannel`
        // parity), not a cosmetic degradation the session shrugs off.
        val bridge = FakeBridge()
        val phases = mutableListOf<Pair<String, String>>()
        val session =
            SwiftCoreCameraSession(
                "192.168.1.1",
                { phase, detail -> phases += phase to detail },
                bridge,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.eventListeners.single().onEnded("The camera closed the connection.")
        runCurrent()

        // Teardown is asynchronous (Connecting while the owner unwinds, Disconnected after);
        // the contract is that the session LEAVES Connected so recovery reconnects.
        assertTrue(session.state.value !is CameraSessionState.Connected)
        assertEquals(
            "eventChannelEnded" to "The camera closed the connection.",
            phases.first(),
        )
    }

    @Test
    fun `recovery of the same body keeps the capture mode until the next readback`() = runTest {
        // physical-C C3/C9 (2026-10-19): a ZR in stills showed the video chrome (record ring,
        // movie value columns) while Reconnecting and on Camera disconnected.
        val bridge = FakeBridge()
        // The event-channel teardown's native disconnect runs on the test scheduler, so the
        // reconnect below starts from Disconnected rather than racing a real IO thread.
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = backgroundScope,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                automaticallyRefreshProperties = false,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        bridge.propertyRefreshPayload = propertyPayload(captureSelector = "photo")
        session.refreshProperties()
        assertEquals("photo", session.cameraProperties.value.captureSelector)

        bridge.eventListeners.single().onEnded("The camera closed the connection.")
        runCurrent()
        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(CameraPropertySnapshot(captureSelector = "photo"), session.cameraProperties.value)
        assertEquals(CameraPropertySnapshot(), session.reportedCameraProperties.value)

        val reconnecting = async { session.connect() }
        runCurrent()
        assertEquals("photo", session.cameraProperties.value.captureSelector)
        bridge.listeners.last().onConnected("ZR", "NIKON ZR", "6001234")
        reconnecting.await()
        assertEquals("photo", session.cameraProperties.value.captureSelector)
        bridge.propertyRefreshPayload = propertyPayload(captureSelector = "video")
        session.refreshProperties()
        assertEquals("video", session.cameraProperties.value.captureSelector)

        session.disconnect()
        assertEquals(CameraPropertySnapshot(), session.cameraProperties.value)
    }

    @Test
    fun `USB event channel end tears down its native owner`() = runTest {
        val bridge = FakeBridge()
        val transport = FakeUsbTransport()
        val session =
            SwiftCoreCameraSession(
                host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                automaticallyRefreshProperties = false,
                usbTransport = transport,
                cameraNameHint = "Nikon USB camera",
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.eventListeners.single().onEnded("The camera closed the USB event endpoint.")

        assertEquals(CameraSessionState.Connecting, session.state.value)
        runCurrent()
        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(1, bridge.disconnects)
        assertTrue(transport.isClosed())
    }

    @Test
    fun `USB event teardown waits for an in-flight camera command`() = runTest {
        val bridge = FakeBridge()
        val transport = FakeUsbTransport()
        val session =
            SwiftCoreCameraSession(
                host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                automaticallyRefreshProperties = false,
                usbTransport = transport,
                cameraNameHint = "Nikon USB camera",
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val commandStarted = CountDownLatch(1)
        val releaseCommand = CountDownLatch(1)
        bridge.controlHandler = { _, _ ->
            commandStarted.countDown()
            check(releaseCommand.await(5, TimeUnit.SECONDS))
            NikonNative.CONTROL_COMMAND_ACCEPTED
        }
        val command = async(Dispatchers.Default) { session.applyControl(CameraControl.ISO, "800") }
        try {
            assertTrue(commandStarted.await(5, TimeUnit.SECONDS))
            bridge.eventListeners.single().onEnded("The camera closed the USB event endpoint.")
            runCurrent()

            assertEquals(CameraSessionState.Connecting, session.state.value)
            assertEquals(0, bridge.disconnects)

            releaseCommand.countDown()
            command.await()
            runCurrent()
        } finally {
            releaseCommand.countDown()
        }

        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(1, bridge.disconnects)
        assertTrue(transport.isClosed())
    }

    @Test
    fun `USB reconnect after event teardown does not reuse the closed transport`() = runTest {
        // Field report #315 (Redmi K90 Ultra): handshake succeeded, the interrupt
        // channel ended, then every reconnect failed in ~1 ms. Monitor recovery
        // called connect() on the same session, which handed the already-closed
        // Kotlin transport back to JNI.
        val bridge = FakeBridge()
        val transport = FakeUsbTransport()
        val session =
            SwiftCoreCameraSession(
                host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                automaticallyRefreshProperties = false,
                usbTransport = transport,
                cameraNameHint = "Nikon USB camera",
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.eventListeners.single().onEnded("The camera closed the USB event endpoint.")
        runCurrent()
        assertTrue(transport.isClosed())

        val reconnecting = async { session.connect() }
        runCurrent()
        reconnecting.await()

        assertEquals(1, bridge.usbConnects.size)
        assertEquals(CameraSessionState.Disconnected, session.state.value)
    }

    @Test
    fun `USB reconnect after event teardown opens a fresh transport`() = runTest {
        val bridge = FakeBridge()
        val first = FakeUsbTransport()
        val second = FakeUsbTransport()
        val session =
            SwiftCoreCameraSession(
                host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                automaticallyRefreshProperties = false,
                usbTransport = first,
                usbReopener = {
                    UsbPtpOpenResult.Opened(
                        transport = second,
                        hostKey = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
                        displayName = "Nikon USB camera",
                    )
                },
                cameraNameHint = "Nikon USB camera",
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        bridge.eventListeners.single().onEnded("The camera closed the USB event endpoint.")
        runCurrent()
        assertTrue(first.isClosed())

        val reconnecting = async { session.connect() }
        runCurrent()
        assertEquals(2, bridge.usbConnects.size)
        assertEquals(second, bridge.usbConnects.last().transport)
        bridge.listeners.last().onConnected("ZR", "NIKON ZR", "6001234")
        reconnecting.await()

        assertTrue(session.state.value is CameraSessionState.Connected)
        assertFalse(second.isClosed())
    }

    @Test
    fun `initial semantic readback publishes a typed property state flow`() = runTest {
        val bridge = FakeBridge()
        bridge.propertyRefreshPayload = propertyPayload()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 60_000,
                selectorPollIntervalMillis = 60_000,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()

        assertEquals(800L, session.cameraProperties.value.iso)
        assertEquals("M", session.cameraProperties.value.exposureMode)
        assertEquals("1/50", session.cameraProperties.value.shutterSpeed)
        assertEquals("f/2.8", session.cameraProperties.value.iris)
        assertEquals("Color temp", session.cameraProperties.value.whiteBalanceMode)
        assertEquals(5_600, session.cameraProperties.value.whiteBalanceKelvin)
        assertEquals("6K · 25p", session.cameraProperties.value.resolutionFrameRate)
        assertEquals("R3D NE", session.cameraProperties.value.codecSelection)
        assertEquals("Neutral", session.cameraProperties.value.whiteBalanceTint)
        assertEquals(
            listOf("90°", "180°", "360°"),
            session.cameraProperties.value.controlCapabilities.shutterValues,
        )
        assertEquals(
            listOf("6K · 25p", "4K · 60p"),
            session.cameraProperties.value.controlCapabilities.resolutionFrameRates,
        )
        assertEquals(
            listOf("1600", "3200"),
            session.cameraProperties.value.controlCapabilities.isoValues,
        )
        assertEquals(
            listOf("50", "204800"),
            session.cameraProperties.value.controlCapabilities.options(CameraControl.STILL_ISO),
        )
        assertEquals(
            listOf("f/2.8", "f/4"),
            session.cameraProperties.value.controlCapabilities.irisValues,
        )
        assertEquals(
            listOf("Sunny", "5600K"),
            session.cameraProperties.value.controlCapabilities.whiteBalanceValues,
        )
        assertEquals(
            listOf("AF-C", "MF"),
            session.cameraProperties.value.controlCapabilities.focusModes,
        )
        assertEquals(
            listOf("Wide-L", "Subject tracking"),
            session.cameraProperties.value.controlCapabilities.focusAreas,
        )
        assertEquals(
            listOf("People", "Animal"),
            session.cameraProperties.value.controlCapabilities.focusSubjects,
        )
        assertEquals(
            listOf("Auto", "12"),
            session.cameraProperties.value.controlCapabilities.audioSensitivities,
        )
        assertEquals(
            listOf("Line", "Microphone"),
            session.cameraProperties.value.controlCapabilities.audioInputs,
        )
        assertEquals(
            listOf("OFF", "ON"),
            session.cameraProperties.value.controlCapabilities.windFilters,
        )
        assertEquals(
            listOf("OFF", "ON"),
            session.cameraProperties.value.controlCapabilities.attenuators,
        )
        assertEquals(
            listOf("OFF", "ON"),
            session.cameraProperties.value.controlCapabilities.audio32BitFloat,
        )
        assertEquals("24-70mm f/2.8", session.cameraProperties.value.lens)
        assertEquals("AF-C", session.cameraProperties.value.focusMode)
        assertEquals("Line", session.cameraProperties.value.audioInput)
        assertEquals(500_000_000_000, session.cameraProperties.value.storage?.freeSpaceBytes)
        assertEquals(
            CameraPropertyRefreshStatus.Ready,
            session.propertyRefreshStatus.value,
        )
        assertEquals(
            listOf(
                FakeBridge.PropertyRefreshRequest(
                    request = NikonNative.PROPERTY_REFRESH_BOOTSTRAP,
                    recording = false,
                    propertyCode = 0L,
                ),
            ),
            bridge.refreshRequests(),
        )

        session.disconnect()
    }

    @Test
    fun `EV fast polling interleaves needle reads between round-robin ticks`() = runTest {
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 3_000,
                evIndicatorPollIntervalMillis = 750,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()
        bridge.clearRefreshRequests()

        // Off (but connected): the photo/video selector fast-polls every 750 ms so
        // the chrome flips ~1 s after the body's lever, with a round-robin NEXT every
        // 4th tick (holding the ~3 s heavy cadence). No EV needle reads.
        advanceTimeBy(3_100)
        runCurrent()
        assertEquals(
            listOf(
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_NEXT,
            ),
            bridge.refreshRequests().map { it.request },
        )

        // On: the fast lane switches from the selector to the EV needle after the
        // in-flight delay, then the needle reads every 750 ms with the round-robin
        // kept at its stride.
        session.setExposureIndicatorFastPolling(true)
        advanceTimeBy(3_100)
        runCurrent()
        bridge.clearRefreshRequests()
        advanceTimeBy(3_100)
        runCurrent()
        // The needle reads every 750 ms and the heavy round-robin lands once per
        // 3 s window; four EV reads interleaved with a single NEXT, and the
        // selector fast-lane yields to the needle (no selector reads).
        val evPhase = bridge.refreshRequests().map { it.request }
        assertEquals(4, evPhase.count { it == NikonNative.PROPERTY_REFRESH_EV_INDICATOR })
        assertEquals(1, evPhase.count { it == NikonNative.PROPERTY_REFRESH_NEXT })
        assertTrue(evPhase.none { it == NikonNative.PROPERTY_REFRESH_SELECTOR })

        // Off again: the fast lane returns to the selector; no EV reads, the
        // selector polls fast, and the heavy round-robin runs at its 3 s stride
        // (two NEXT ticks across 6.2 s).
        session.setExposureIndicatorFastPolling(false)
        advanceTimeBy(800)
        runCurrent()
        bridge.clearRefreshRequests()
        advanceTimeBy(6_200)
        runCurrent()
        val offAgain = bridge.refreshRequests().map { it.request }
        assertTrue(offAgain.none { it == NikonNative.PROPERTY_REFRESH_EV_INDICATOR })
        assertTrue(offAgain.any { it == NikonNative.PROPERTY_REFRESH_SELECTOR })
        assertEquals(2, offAgain.count { it == NikonNative.PROPERTY_REFRESH_NEXT })

        session.disconnect()
    }

    @Test
    fun `auto-exposure fast polling alternates with the selector`() = runTest {
        val bridge = FakeBridge()
        bridge.propertyRefreshPayload = propertyPayload() + "\nautoExposurePoll\ttrue"
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 3_000,
                selectorPollIntervalMillis = 750,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()
        bridge.clearRefreshRequests()
        advanceTimeBy(3_100)
        runCurrent()

        assertEquals(
            listOf(
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_AUTO_EXPOSURE,
                NikonNative.PROPERTY_REFRESH_SELECTOR,
                NikonNative.PROPERTY_REFRESH_AUTO_EXPOSURE,
                NikonNative.PROPERTY_REFRESH_NEXT,
            ),
            bridge.refreshRequests().map { it.request },
        )

        session.disconnect()
    }

    @Test
    fun `property events debounce and coalesce into one semantic refresh`() = runTest {
        val bridge = FakeBridge()
        bridge.propertyRefreshHandler = { request ->
            if (request.request == NikonNative.PROPERTY_REFRESH_EVENT) {
                propertyPayload(iso = 1_250, warningRaw = 7, temperatureStatus = "CHECK")
            } else {
                propertyPayload()
            }
        }
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 60_000,
                selectorPollIntervalMillis = 60_000,
                propertyEventDebounceMillis = 250,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()
        bridge.clearRefreshRequests()

        bridge.eventListeners.single().onEvent(0x4006, 9, longArrayOf(0xD0A4))
        bridge.eventListeners.single().onEvent(0x4006, 10, longArrayOf(0xD0A4))
        advanceTimeBy(249)
        runCurrent()
        assertEquals(emptyList(), bridge.refreshRequests())

        advanceTimeBy(1)
        runCurrent()

        assertEquals(
            listOf(
                FakeBridge.PropertyRefreshRequest(
                    request = NikonNative.PROPERTY_REFRESH_EVENT,
                    recording = false,
                    propertyCode = 0xD0A4,
                ),
            ),
            bridge.refreshRequests(),
        )
        assertEquals(1_250L, session.cameraProperties.value.iso)
        assertEquals(7, session.cameraProperties.value.warningRaw)
        assertEquals(CameraPropertyRefreshStatus.Ready, session.propertyRefreshStatus.value)

        session.disconnect()
    }

    @Test
    fun `a burst past the cap is finished on the next pass, in announcement order`() = runTest {
        // #268: the drain used to `take(cap)` and then clear, so everything past the cap was
        // silently dropped and that readout stayed stale until the ~20 s round-robin.
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 60_000,
                selectorPollIntervalMillis = 60_000,
                propertyEventDebounceMillis = 250,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()
        bridge.clearRefreshRequests()

        val burst = listOf(0xD0A4L, 0xD1A1L, 0xD1A2L, 0xD1A3L, 0xD1A4L, 0xD1A5L)
        burst.forEach { bridge.eventListeners.single().onEvent(0x4006, 9, longArrayOf(it)) }

        advanceTimeBy(250)
        runCurrent()
        // MAX_EVENT_PROPERTY_REFRESHES (private); matches the core's
        // CameraAnnouncedPropertyQueue.batchLimit.
        assertEquals(burst.take(4), bridge.refreshRequests().map { it.propertyCode })

        // The overflow was kept, not dropped: a follow-up pass reads it.
        advanceTimeBy(250)
        runCurrent()
        assertEquals(burst, bridge.refreshRequests().map { it.propertyCode })

        session.disconnect()
    }

    @Test
    fun `a body that keeps announcing cannot defer the read indefinitely`() = runTest {
        // #268: cancel-and-reschedule made this a RESETTING debounce, so an operator holding an
        // aperture ring pushed the read out for as long as the turn lasted.
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 60_000,
                selectorPollIntervalMillis = 60_000,
                propertyEventDebounceMillis = 250,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()
        bridge.clearRefreshRequests()

        bridge.eventListeners.single().onEvent(0x4006, 9, longArrayOf(0xD0A4))
        advanceTimeBy(200)
        runCurrent()
        // Still turning: a second detent lands before the window closes.
        bridge.eventListeners.single().onEvent(0x4006, 10, longArrayOf(0xD1A1))
        advanceTimeBy(50)
        runCurrent()

        // 250 ms after the FIRST announcement, both have been read.
        assertEquals(listOf(0xD0A4L, 0xD1A1L), bridge.refreshRequests().map { it.propertyCode })

        session.disconnect()
    }

    @Test
    fun `property refresh is single flight with concurrent manual requests`() = runTest {
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                automaticallyRefreshProperties = false,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val firstNativeRead = CountDownLatch(1)
        val releaseFirstRead = CountDownLatch(1)
        val secondNativeRead = CountDownLatch(1)
        bridge.propertyRefreshHandler = { request ->
            if (bridge.refreshRequests().size == 1) {
                firstNativeRead.countDown()
                check(releaseFirstRead.await(5, TimeUnit.SECONDS))
            } else {
                secondNativeRead.countDown()
            }
            propertyPayload(iso = if (request.propertyCode == 0L) 800 else 1_000)
        }

        val first = async(Dispatchers.Default) { session.refreshProperties() }
        try {
            assertTrue(firstNativeRead.await(5, TimeUnit.SECONDS))
            val second = async(Dispatchers.Default) { session.refreshProperties() }

            assertFalse(secondNativeRead.await(150, TimeUnit.MILLISECONDS))
            assertEquals(1, bridge.maximumRefreshConcurrency())

            releaseFirstRead.countDown()
            first.await()
            second.await()
        } finally {
            releaseFirstRead.countDown()
        }

        assertEquals(2, bridge.refreshRequests().size)
        assertEquals(1, bridge.maximumRefreshConcurrency())
        session.disconnect()
    }

    @Test
    fun `disconnect clears a manual refresh completing during teardown`() = runTest {
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                automaticallyRefreshProperties = false,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()

        val nativeReadStarted = CountDownLatch(1)
        val releaseNativeRead = CountDownLatch(1)
        bridge.propertyRefreshHandler = {
            nativeReadStarted.countDown()
            check(releaseNativeRead.await(5, TimeUnit.SECONDS))
            propertyPayload(iso = 1_600)
        }

        val refresh = async(Dispatchers.Default) { session.refreshProperties() }
        val idleObserved = CountDownLatch(1)
        val observeIdle =
            async(Dispatchers.Default) {
                session.propertyRefreshStatus.first { it == CameraPropertyRefreshStatus.Idle }
                idleObserved.countDown()
            }
        try {
            assertTrue(nativeReadStarted.await(5, TimeUnit.SECONDS))
            assertEquals(CameraPropertyRefreshStatus.Refreshing, session.propertyRefreshStatus.value)

            val disconnect = async(Dispatchers.Default) { session.disconnect() }
            // `runTest` advances virtual time immediately when a StateFlow await
            // suspends. The teardown runs on the real default dispatcher, so a
            // virtual `withTimeout` can race it on a busy CI runner. The latch
            // observes the same public state transition against wall-clock time.
            assertTrue(idleObserved.await(5, TimeUnit.SECONDS))
            releaseNativeRead.countDown()
            refresh.await()
            disconnect.await()
        } finally {
            releaseNativeRead.countDown()
            observeIdle.cancelAndJoin()
        }

        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(CameraPropertyRefreshStatus.Idle, session.propertyRefreshStatus.value)
        assertNull(session.cameraProperties.value.iso)
    }

    @Test
    fun `unsupported failures preserve state and disconnect cancels pending refreshes`() = runTest {
        val bridge = FakeBridge()
        val session =
            SwiftCoreCameraSession(
                host = "192.168.1.1",
                phaseLogger = { _, _ -> },
                core = bridge,
                propertyRefreshScope = this,
                propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
                propertyPollIntervalMillis = 100,
                propertyEventDebounceMillis = 50,
            )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        runCurrent()

        bridge.clearRefreshRequests()
        bridge.propertyRefreshPayload = propertyPayload(result = "unsupported", iso = 640)
        session.refreshProperties()
        assertEquals(640L, session.cameraProperties.value.iso)
        assertEquals(
            CameraPropertyRefreshStatus.Degraded(
                CameraPropertyRefreshFailure.UNSUPPORTED_PROPERTY,
            ),
            session.propertyRefreshStatus.value,
        )
        assertTrue(session.state.value is CameraSessionState.Connected)

        bridge.propertyRefreshPayload = null
        session.refreshProperties()
        assertEquals(640L, session.cameraProperties.value.iso)
        assertEquals(
            CameraPropertyRefreshStatus.Degraded(
                CameraPropertyRefreshFailure.TRANSPORT_FAILED,
            ),
            session.propertyRefreshStatus.value,
        )

        bridge.propertyRefreshPayload = "result\tunknown"
        session.refreshProperties()
        assertEquals(640L, session.cameraProperties.value.iso)
        assertEquals(
            CameraPropertyRefreshStatus.Degraded(
                CameraPropertyRefreshFailure.TRANSPORT_FAILED,
            ),
            session.propertyRefreshStatus.value,
        )

        bridge.clearRefreshRequests()
        bridge.eventListeners.single().onEvent(0x4006, 11, longArrayOf(0xD0A4))
        session.disconnect()
        advanceTimeBy(1_000)
        runCurrent()

        assertEquals(CameraSessionState.Disconnected, session.state.value)
        assertEquals(CameraPropertyRefreshStatus.Idle, session.propertyRefreshStatus.value)
        assertEquals(null, session.cameraProperties.value.iso)
        assertEquals(emptyList(), bridge.refreshRequests())
    }

    @Test
    fun `explicit admission cannot be borrowed by a replacement session`() = runTest {
        val bridge = FakeBridge()
        val source = quietSession(bridge)
        val replacement = quietSession(bridge)
        val connecting = async { replacement.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        val admission = CameraCommandAdmission(source) { true }
        assertEquals(CameraRecordingException.CommandRejected,
            assertFailsWith<CameraRecordingException> { replacement.setRecording(true, admission) })
        assertEquals(CameraControlException.CommandRejected,
            assertFailsWith<CameraControlException> {
                replacement.applyControl(CameraControl.ISO, "1600", admission)
            })
        assertEquals(CameraFocusException.CommandRejected,
            assertFailsWith<CameraFocusException> {
                replacement.changeAfArea(CameraFocusPoint(10, 20), admission)
            })
        assertTrue(bridge.recordingRequests.isEmpty())
        assertTrue(bridge.controlRequests.isEmpty())
        assertTrue(bridge.focusRequests.isEmpty())
        assertEquals(CameraRecordingState.STANDBY, replacement.recordingState.value)
        replacement.setRecording(true)
        assertEquals(1, bridge.recordingRequests.size)
    }

    @Test
    fun `revoked mutex waiters never mutate optimistic state or reach native dispatch`() = runTest {
        val bridge = FakeBridge()
        val session = quietSession(bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        session.refreshProperties()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        bridge.controlHandler = { _, _ ->
            entered.countDown()
            check(release.await(5, TimeUnit.SECONDS))
            NikonNative.CONTROL_COMMAND_ACCEPTED
        }
        val direct = async(Dispatchers.Default) { session.applyControl(CameraControl.ISO, "1600") }
        val current = AtomicBoolean(true)
        val admission = CameraCommandAdmission(session, current::get)
        try {
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val record = async { runCatching { session.setRecording(true, admission) }.exceptionOrNull() }
            val write = async {
                runCatching { session.applyControl(CameraControl.ISO, "3200", admission) }.exceptionOrNull()
            }
            val focus = async {
                runCatching { session.changeAfArea(CameraFocusPoint(10, 20), admission) }.exceptionOrNull()
            }
            runCurrent()
            assertFalse(record.isCompleted)
            assertFalse(write.isCompleted)
            assertFalse(focus.isCompleted)
            current.set(false)
            release.countDown()
            direct.await()
            assertEquals(CameraRecordingException.CommandRejected, record.await())
            assertEquals(CameraControlException.CommandRejected, write.await())
            assertEquals(CameraFocusException.CommandRejected, focus.await())
            assertEquals(listOf(CameraControl.ISO to "1600"), bridge.controlRequests)
            assertTrue(bridge.recordingRequests.isEmpty())
            assertTrue(bridge.focusRequests.isEmpty())
            assertEquals(1600L, session.cameraProperties.value.iso)
            assertEquals(CameraRecordingState.STANDBY, session.recordingState.value)
        } finally {
            release.countDown()
        }
    }

    @Test
    fun `revocation inside the IO queue refuses all three native entry points and restores state`() = runTest {
        val bridge = FakeBridge()
        val native = PausedCommandDispatcher()
        val session = SwiftCoreCameraSession(
            host = "192.168.1.1", phaseLogger = { _, _ -> }, core = bridge,
            propertyRefreshScope = backgroundScope, automaticallyRefreshProperties = false,
            cameraCommandDispatcher = native,
        )
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        session.refreshProperties()
        val current = AtomicBoolean(true)
        val admission = CameraCommandAdmission(session, current::get)
        val operations: List<suspend () -> Unit> = listOf(
            { session.setRecording(true, admission) },
            { session.applyControl(CameraControl.ISO, "1600", admission) },
            { session.changeAfArea(CameraFocusPoint(10, 20), admission); Unit },
        )
        val refusals = listOf(
            CameraRecordingException.CommandRejected,
            CameraControlException.CommandRejected,
            CameraFocusException.CommandRejected,
        )
        for ((index, operation) in operations.withIndex()) {
            current.set(true)
            val result = async(start = CoroutineStart.UNDISPATCHED) { runCatching { operation() }.exceptionOrNull() }
            assertEquals(1, native.pendingCount)
            assertFalse(result.isCompleted)
            if (index == 0) assertEquals(CameraRecordingState.STARTING, session.recordingState.value)
            if (index == 1) assertEquals(1600L, session.cameraProperties.value.iso)
            current.set(false)
            native.runNext()
            runCurrent()
            assertEquals(refusals[index], result.await())
            assertEquals(CameraRecordingState.STANDBY, session.recordingState.value)
            assertEquals(800L, session.cameraProperties.value.iso)
        }
        assertTrue(bridge.recordingRequests.isEmpty())
        assertTrue(bridge.controlRequests.isEmpty())
        assertTrue(bridge.focusRequests.isEmpty())
    }

    @Test
    fun `accepted native operations retain their completion and rejection rollback after revocation`() = runTest {
        for (accepted in listOf(true, false)) {
            val bridge = FakeBridge()
            val session = quietSession(bridge)
            val connecting = async { session.connect() }
            runCurrent()
            bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
            connecting.await()
            session.refreshProperties()
            val current = AtomicBoolean(true)
            val admission = CameraCommandAdmission(session, current::get)
            bridge.controlHandler = { _, _ ->
                // This is already inside the real bridge call, beyond the admission boundary.
                current.set(false)
                if (accepted) NikonNative.CONTROL_COMMAND_ACCEPTED else NikonNative.CONTROL_COMMAND_REJECTED
            }
            val error = runCatching { session.applyControl(CameraControl.ISO, "1600", admission) }.exceptionOrNull()
            assertEquals(if (accepted) null else CameraControlException.CommandRejected, error)
            assertEquals(if (accepted) 1600L else 800L, session.cameraProperties.value.iso)
            assertEquals(listOf(CameraControl.ISO to "1600"), bridge.controlRequests)
            bridge.controlHandler = null
            // An unrelated direct operator command still works while that receipt is revoked.
            session.applyControl(CameraControl.ISO, "3200")
            assertEquals(3200L, session.cameraProperties.value.iso)
        }
    }

    private class PausedCommandDispatcher : CoroutineDispatcher() {
        private val work = ArrayDeque<Runnable>()
        val pendingCount: Int get() = work.size
        override fun dispatch(context: CoroutineContext, block: Runnable) { work.addLast(block) }
        fun runNext() { work.removeFirst().run() }
    }

    private class FakeBridge : SwiftCoreSessionBridge {
        data class PtpIpConnect(
            val host: String,
            val connectionOwner: Long,
            val connectionStrategy: PtpIpConnectionStrategy,
            val initiatorGuid: ByteArray,
        )

        data class UsbConnect(
            val transport: UsbPtpTransport,
            val host: String,
            val cameraNameHint: String,
            val connectionOwner: Long,
        )

        data class PropertyRefreshRequest(
            val request: Int,
            val recording: Boolean,
            val propertyCode: Long,
        )

        @Volatile var available: Boolean = true
        override val isAvailable: Boolean
            get() = available
        val listeners = mutableListOf<NikonNative.SessionListener>()
        val hostConnects = mutableListOf<String>()
        val ptpIpConnects = mutableListOf<PtpIpConnect>()
        val usbConnects = mutableListOf<UsbConnect>()
        val eventListeners = mutableListOf<NikonNative.SessionEventListener>()
        val recordingRequests = mutableListOf<Pair<Long, Boolean>>()
        val controlRequests = mutableListOf<Pair<CameraControl, String>>()
        val focusRequests = mutableListOf<CameraFocusPoint>()
        val focusStyles = mutableListOf<TouchFocusStyle>()
        var focusResetRequests = 0
        val disconnectOwners = mutableListOf<Long>()
        private val refreshLock = Any()
        private val propertyRefreshRequests = mutableListOf<PropertyRefreshRequest>()
        private var activeRefreshes = 0
        private var maximumRefreshes = 0
        @Volatile var propertyRefreshPayload: String? = propertyPayload()
        @Volatile var propertyRefreshHandler: ((PropertyRefreshRequest) -> String?)? = null
        @Volatile var disconnectHandler: ((Long) -> Unit)? = null
        var controlResult = NikonNative.CONTROL_COMMAND_ACCEPTED
        var controlHandler: ((CameraControl, String) -> Int)? = null
        var focusResult = NikonNative.FOCUS_COMMAND_ACCEPTED
        var focusResetResult = NikonNative.FOCUS_COMMAND_ACCEPTED
        var focusHandler: ((CameraFocusPoint) -> Int)? = null
        var roundTripMilliseconds: Double? = null
        var disconnects = 0
        @Volatile var activeRackStopHandler: (() -> Unit)? = null
        var activeRackStops = 0

        override fun requestActiveFocusRackStop(connectionOwner: Long) {
            owned("requestActiveFocusRackStop", connectionOwner)
            activeRackStops += 1
            activeRackStopHandler?.invoke()
        }
        override fun connect(
            host: String,
            connectionOwner: Long,
            listener: NikonNative.SessionListener,
        ) {
            hostConnects += host
            listeners += listener
        }

        override fun connect(
            host: String,
            connectionOwner: Long,
            connectionStrategy: PtpIpConnectionStrategy,
            initiatorGuid: ByteArray,
            listener: NikonNative.SessionListener,
        ) {
            hostConnects += host
            ptpIpConnects +=
                PtpIpConnect(
                    host = host,
                    connectionOwner = connectionOwner,
                    connectionStrategy = connectionStrategy,
                    initiatorGuid = initiatorGuid.copyOf(),
                )
            listeners += listener
        }

        override fun connectUsb(
            transport: UsbPtpTransport,
            host: String,
            cameraNameHint: String,
            connectionOwner: Long,
            listener: NikonNative.SessionListener,
        ) {
            usbConnects += UsbConnect(transport, host, cameraNameHint, connectionOwner)
            listeners += listener
        }

        /** Every session-scoped call as (entry point, connection owner), in order. */
        private val ownedCalls = mutableListOf<Pair<String, Long>>()

        fun ownedCalls(): List<Pair<String, Long>> = synchronized(ownedCalls) { ownedCalls.toList() }

        fun ownersOf(entryPoint: String): Set<Long> =
            ownedCalls().filter { it.first == entryPoint }.map { it.second }.toSet()

        private fun owned(entryPoint: String, connectionOwner: Long) {
            synchronized(ownedCalls) { ownedCalls += entryPoint to connectionOwner }
        }

        @Volatile var liveListener: NikonNative.LiveFrameListener? = null
        val liveViewStarted = CountDownLatch(1)
        val liveViewStopped = CountDownLatch(1)

        override fun startEventStream(
            connectionOwner: Long,
            listener: NikonNative.SessionEventListener,
        ) {
            owned("startEventStream", connectionOwner)
            eventListeners += listener
        }

        override fun readProperty(connectionOwner: Long, code: Int): String? {
            owned("readProperty", connectionOwner)
            return null
        }

        val capabilityScans = mutableListOf<Pair<Long, Boolean>>()

        override fun capabilityScan(connectionOwner: Long, recording: Boolean): String {
            owned("capabilityScan", connectionOwner)
            capabilityScans += connectionOwner to recording
            return "OpenCine Nikon capability scan v1"
        }

        override fun refreshPropertySnapshot(
            connectionOwner: Long,
            request: Int,
            recording: Boolean,
            propertyCode: Long,
        ): String? {
            owned("refreshPropertySnapshot", connectionOwner)
            val entry = PropertyRefreshRequest(request, recording, propertyCode)
            synchronized(refreshLock) {
                propertyRefreshRequests += entry
                activeRefreshes += 1
                maximumRefreshes = maxOf(maximumRefreshes, activeRefreshes)
            }
            try {
                return propertyRefreshHandler?.invoke(entry) ?: propertyRefreshPayload
            } finally {
                synchronized(refreshLock) {
                    activeRefreshes -= 1
                }
            }
        }

        fun refreshRequests(): List<PropertyRefreshRequest> =
            synchronized(refreshLock) { propertyRefreshRequests.toList() }

        fun clearRefreshRequests() {
            synchronized(refreshLock) { propertyRefreshRequests.clear() }
        }

        fun maximumRefreshConcurrency(): Int = synchronized(refreshLock) { maximumRefreshes }

        @Volatile var recordingResult: Int = NikonNative.RECORDING_COMMAND_ACCEPTED
        @Volatile var refusalWire: String? = null

        override fun setRecording(connectionOwner: Long, recording: Boolean): Int {
            owned("setRecording", connectionOwner)
            recordingRequests += connectionOwner to recording
            return recordingResult
        }

        override fun recordRefusal(connectionOwner: Long): String? {
            owned("recordRefusal", connectionOwner)
            return refusalWire
        }

        override fun latestRoundTripMilliseconds(connectionOwner: Long): Double? {
            owned("latestRoundTripMilliseconds", connectionOwner)
            return roundTripMilliseconds
        }

        override fun applyControl(
            connectionOwner: Long,
            control: CameraControl,
            label: String,
        ): Int {
            owned("applyControl", connectionOwner)
            controlRequests += control to label
            return controlHandler?.invoke(control, label) ?: controlResult
        }

        override fun initiateStillCapture(connectionOwner: Long, preserveFocus: Boolean): Int {
            owned("initiateStillCapture", connectionOwner)
            return NikonNative.RECORDING_COMMAND_ACCEPTED
        }

        override fun pollStillRelease(connectionOwner: Long): Int {
            owned("pollStillRelease", connectionOwner)
            return 0
        }

        override fun terminateStillCapture(connectionOwner: Long): Int {
            owned("terminateStillCapture", connectionOwner)
            return NikonNative.RECORDING_COMMAND_ACCEPTED
        }

        override fun setStillBurstBracket(connectionOwner: Long, active: Boolean): Int {
            owned("setStillBurstBracket", connectionOwner)
            return NikonNative.RECORDING_COMMAND_ACCEPTED
        }

        var remoteModeResult = NikonNative.CONTROL_COMMAND_ACCEPTED
        var remoteModeHolds = 0

        override fun holdRemoteMode(connectionOwner: Long): Int {
            owned("holdRemoteMode", connectionOwner)
            remoteModeHolds += 1
            return remoteModeResult
        }

        override fun mfDrive(connectionOwner: Long, towardNear: Boolean, pulses: Int): Int {
            owned("mfDrive", connectionOwner)
            return 0
        }

        var openCaptureStartAnswer: Long = 20L
        var openCaptureStopAnswer: Int = 0
        var openCaptureInfoAnswer: String? = "2 20 0"
        val openCaptureSorts = mutableListOf<Int>()

        override fun startOpenCapture(connectionOwner: Long, sort: Int): Long {
            owned("startOpenCapture", connectionOwner)
            synchronized(openCaptureSorts) { openCaptureSorts += sort }
            return openCaptureStartAnswer
        }

        override fun stopOpenCapture(connectionOwner: Long): Int {
            owned("stopOpenCapture", connectionOwner)
            return openCaptureStopAnswer
        }

        override fun openCaptureInfo(connectionOwner: Long, sort: Int): String? {
            owned("openCaptureInfo", connectionOwner)
            synchronized(openCaptureSorts) { openCaptureSorts += sort }
            return openCaptureInfoAnswer
        }

        override fun changeAfArea(
            connectionOwner: Long, point: CameraFocusPoint, style: TouchFocusStyle,
        ): Int {
            owned("changeAfArea", connectionOwner)
            synchronized(focusRequests) {
                focusRequests += point
                focusStyles += style
            }
            return focusHandler?.invoke(point) ?: focusResult
        }

        override fun resetFocusPoint(connectionOwner: Long): Int {
            owned("resetFocusPoint", connectionOwner)
            focusResetRequests += 1
            return focusResetResult
        }

        override fun seedStillReviewBaseline(connectionOwner: Long): Int {
            owned("seedStillReviewBaseline", connectionOwner)
            return 0
        }

        override fun resolveNewestStillHandle(connectionOwner: Long): Int {
            owned("resolveNewestStillHandle", connectionOwner)
            return 7
        }

        override fun stillThumbnail(connectionOwner: Long, handle: Int): ByteArray? {
            owned("stillThumbnail", connectionOwner)
            return byteArrayOf(1)
        }

        override fun stillImage(connectionOwner: Long, handle: Int): ByteArray? {
            owned("stillImage", connectionOwner)
            return byteArrayOf(2)
        }

        override fun cancelStillImage(connectionOwner: Long) {
            owned("cancelStillImage", connectionOwner)
        }

        override fun setObjectRating(connectionOwner: Long, handle: Int, stars: Int): Int {
            owned("setObjectRating", connectionOwner)
            return stars
        }

        override fun configureLiveView(
            connectionOwner: Long,
            request: SwiftLiveViewRequest,
        ): Boolean {
            owned("configureLiveView", connectionOwner)
            return true
        }

        override fun startLiveView(connectionOwner: Long, listener: NikonNative.LiveFrameListener) {
            owned("startLiveView", connectionOwner)
            liveListener = listener
            liveViewStarted.countDown()
        }

        override fun stopLiveView(connectionOwner: Long) {
            owned("stopLiveView", connectionOwner)
            liveViewStopped.countDown()
        }

        override fun disconnect(connectionOwner: Long) {
            disconnects++
            disconnectOwners += connectionOwner
            disconnectHandler?.invoke(connectionOwner)
            usbConnects.lastOrNull { it.connectionOwner == connectionOwner }?.transport?.close()
        }
    }

    private class FakeUsbTransport : UsbPtpTransport {
        private var closed = false

        override fun writeBulk(bytes: ByteArray, timeoutMillis: Int): Int =
            if (closed) -1 else bytes.size

        override fun readBulk(maxBytes: Int, timeoutMillis: Int): ByteArray? = null

        override fun readEvent(maxBytes: Int, timeoutMillis: Int): ByteArray? = null

        override fun isClosed(): Boolean = closed

        override fun close() {
            closed = true
        }
    }

    private fun usbSession(
        bridge: FakeBridge,
        transport: FakeUsbTransport,
    ): SwiftCoreCameraSession =
        SwiftCoreCameraSession(
            host = "usb:5d6f4d746ecf9da40a1b0ce273d3d8d3",
            phaseLogger = { _, _ -> },
            core = bridge,
            usbTransport = transport,
            cameraNameHint = "Nikon USB camera",
        )

    private suspend fun assertControlFailure(
        session: SwiftCoreCameraSession,
        expected: CameraControlException,
    ) {
        try {
            session.applyControl(CameraControl.ISO, "800")
            throw AssertionError("Expected $expected")
        } catch (actual: CameraControlException) {
            assertEquals(expected, actual)
        }
    }

    /** No background poll loop, so owner assertions see only the calls a test makes. */
    private fun TestScope.quietSession(bridge: FakeBridge): SwiftCoreCameraSession =
        SwiftCoreCameraSession(
            host = "192.168.1.1",
            phaseLogger = { _, _ -> },
            core = bridge,
            propertyRefreshScope = backgroundScope,
            // The refresh runs on the test scheduler, not Dispatchers.IO, so a readback cannot
            // land after the test has moved on (the recovery capture-mode test flaked on CI).
            propertyRefreshDispatcher = StandardTestDispatcher(testScheduler),
            automaticallyRefreshProperties = false,
        )

    private suspend fun TestScope.connectedSession(bridge: FakeBridge): SwiftCoreCameraSession {
        val session = SwiftCoreCameraSession("192.168.1.1", { _, _ -> }, bridge)
        val connecting = async { session.connect() }
        runCurrent()
        bridge.listeners.single().onConnected("ZR", "NIKON ZR", "6001234")
        connecting.await()
        return session
    }

    private companion object {
        fun propertyPayload(
            result: String = "accepted",
            iso: Int = 800,
            warningRaw: Int = 0,
            temperatureStatus: String = "OK",
            captureSelector: String? = null,
        ): String =
            listOfNotNull(
                "result\t$result",
                captureSelector?.let { "captureSelector\t$it" },
                "iso\t$iso",
                "baseIso\tHigh",
                "exposureMode\tM",
                "shutterMode\tspeed",
                "shutterSpeed\t1/50",
                "iris\tf/2.8",
                "whiteBalanceMode\tColor temp",
                "whiteBalanceKelvin\t5600",
                "resolutionFrameRate\t6K · 25p",
                "codecSelection\tR3D NE",
                "whiteBalanceTint\tNeutral",
                "options.iso\t1600\u001F3200",
                "options.stillIso\t50\u001F204800",
                "options.shutter\t90°\u001F180°\u001F360°",
                "options.iris\tf/2.8\u001Ff/4",
                "options.whiteBalance\tSunny\u001F5600K",
                "options.focusMode\tAF-C\u001FMF",
                "options.focusArea\tWide-L\u001FSubject tracking",
                "options.focusSubject\tPeople\u001FAnimal",
                "options.audioSensitivity\tAuto\u001F12",
                "options.audioInput\tLine\u001FMicrophone",
                "options.windFilter\tOFF\u001FON",
                "options.attenuator\tOFF\u001FON",
                "options.audio32BitFloat\tOFF\u001FON",
                "options.resolutionFrameRate\t6K · 25p\u001F4K · 60p",
                "options.codec\tR3D NE\u001FH.265",
                "batteryPercent\t80",
                "warningRaw\t$warningRaw",
                "temperatureStatus\t$temperatureStatus",
                "storageTotalCapacityBytes\t1000000000000",
                "storageFreeSpaceBytes\t500000000000",
                "lens\t24-70mm f/2.8",
                "focusMode\tAF-C",
                "audioInput\tLine",
            ).joinToString("\n")
    }
}
