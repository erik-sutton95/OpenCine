package com.opencapture.opencine.nikonwire

import com.opencapture.opencine.core.BatteryReading
import com.opencapture.opencine.nikon.NikonCameraBatteryGauge
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * The monitor-relay wire protocol, TRANSCRIBED from the shared core
 * (`Sources/OpenZCineCore/MonitorRelayProtocol.swift`) and pinned to the same byte/JSON vectors
 * in `MonitorRelayWireTest` (the Swift side pins them in `MonitorRelayWireVectorsTests`), so the
 * two implementations cannot quietly disagree. iOS broadcasters and watchers speak exactly this.
 *
 * Framing: `[4-byte big-endian (payload length + 1)][1-byte kind][payload]`.
 * Frame payload: `[4-byte big-endian metadata-JSON length][metadata JSON][image bytes]`.
 * All other payloads are JSON. `Data` fields ride as base64 strings (Swift `Codable`'s wire
 * form); enum-with-associated-values commands ride as single-key objects.
 */
object MonitorRelayWire {
    const val SERVICE_TYPE: String = "_openzcine-mon._tcp"

    /** Wire version. A watcher refuses a host it cannot speak to rather than rendering nonsense. */
    const val VERSION: Int = 2

    /**
     * Additive features inside version 2, declared in each side's hello (absent means 0). Version
     * stays an exact match, so builds from before revisions still join both ways; a host sends a
     * revision-gated kind only to viewers that declared that revision, because an older viewer
     * drops the stream on any kind it does not know. Revision 1: the host shares its look
     * ([Kind.LOOK]).
     */
    const val REVISION: Int = 1

    /** The lowest revision a viewer declares to receive [Kind.LOOK]. */
    const val LOOK_REVISION: Int = 1

    /** Bonjour TXT key naming the camera host this broadcast serves. */
    const val SERVED_CAMERA_TXT_KEY: String = "ch"

    /**
     * TXT key distinguishing a joinable broadcast from a "camera in use" beacon. Absent or any
     * value other than "0" means watchable (older builds advertise no key). The beacon exists
     * so the `ch=` probe shield protects a held camera even when the operator is not sharing.
     */
    const val WATCHABLE_TXT_KEY: String = "w"

    /**
     * Fixed TCP port of the unicast presence check (core `presenceTCPPort`). On networks whose
     * routers filter multicast, a device answering here is the only sighting others get of it.
     */
    const val PRESENCE_TCP_PORT: Int = 15741

    const val MAXIMUM_PAYLOAD_BYTES: Int = 8 * 1024 * 1024

    data class Presence(
        val name: String, val watchable: Boolean,
        val servedCameraHost: String?, val relayPort: Int?,
    )

    /** The deployed passive line schema, without any listing/filtering policy. */
    fun parsePresenceLine(line: String): Presence? {
        val json = try { JSONObject(line.trim()) } catch (_: JSONException) { return null }
        if (json.optInt("v", 0) != 1) return null
        val name = json.optString("n")
        if (name.isBlank()) return null
        return Presence(
            name = name, watchable = json.optInt("w", 1) != 0,
            servedCameraHost = json.optString("ch").takeIf(String::isNotBlank),
            relayPort = json.optInt("p", 0).takeIf { it in 1..65535 },
        )
    }

    /**
     * The one-line unicast presence payload (core `RelayPresence.encodedLine`), newline
     * terminated: `{v:1, n:name, w:0|1, ch:servedCameraHost?, p:relayPort?}`.
     */
    fun relayPresenceLine(
        name: String,
        watchable: Boolean,
        servedCameraHost: String? = null,
        relayPort: Int? = null,
    ): String =
        org.json.JSONObject()
            .apply {
                put("v", 1)
                put("n", name)
                put("w", if (watchable) 1 else 0)
                servedCameraHost?.takeIf(String::isNotBlank)?.let { put("ch", it) }
                relayPort?.let { put("p", it) }
            }
            .toString() + "\n"

    object Kind {
        const val HELLO: Int = 0x01
        const val STATE: Int = 0x02
        const val FRAME: Int = 0x03
        const val CONTROL_TOKEN: Int = 0x04
        const val JOIN_DENIED: Int = 0x05
        /** Host → viewer, revision 1 and later viewers only: the host's look ([Look]). */
        const val LOOK: Int = 0x06
        const val REQUEST_CONTROL: Int = 0x10
        const val RELEASE_CONTROL: Int = 0x11
        const val COMMAND: Int = 0x12

        val all: Set<Int> =
            setOf(
                HELLO,
                STATE,
                FRAME,
                CONTROL_TOKEN,
                JOIN_DENIED,
                LOOK,
                REQUEST_CONTROL,
                RELEASE_CONTROL,
                COMMAND,
            )
    }

    object FrameCodec {
        const val JPEG: Int = 0
        const val HEVC: Int = 1
    }

    fun encodeFrame(kind: Int, payload: ByteArray): ByteArray {
        val out = ByteArray(5 + payload.size)
        writeUInt32BE(out, 0, payload.size + 1)
        out[4] = kind.toByte()
        payload.copyInto(out, 5)
        return out
    }

    /** One decoded message plus how many bytes it consumed. */
    data class Decoded(val kind: Int, val payload: ByteArray, val consumedBytes: Int)

    class DesynchronizedStreamException(message: String) : Exception(message)

    /**
     * Decodes the first whole message in `buffer[0 until available]`, or null when more bytes
     * are needed. Throws on an oversized declaration or unknown kind , the caller must drop the
     * connection rather than try to resynchronise (the iOS rule).
     */
    fun decodeFrame(buffer: ByteArray, available: Int): Decoded? {
        if (available < 5) return null
        val declared = readUInt32BE(buffer, 0)
        if (declared < 1) throw DesynchronizedStreamException("declared length $declared")
        if (declared - 1 > MAXIMUM_PAYLOAD_BYTES) {
            throw DesynchronizedStreamException("payload too large (${declared - 1})")
        }
        val total = 4 + declared
        if (available < total) return null
        val kind = buffer[4].toInt() and 0xFF
        if (kind !in Kind.all) throw DesynchronizedStreamException("unknown kind $kind")
        return Decoded(kind, buffer.copyOfRange(5, total), total)
    }

    // MARK: Frame payload

    data class FramePayload(val metadata: FrameMetadata, val image: ByteArray)

    fun encodeFramePayload(metadata: FrameMetadata, image: ByteArray): ByteArray {
        val json = metadata.toJson().toString().toByteArray(Charsets.UTF_8)
        val out = ByteArray(4 + json.size + image.size)
        writeUInt32BE(out, 0, json.size)
        json.copyInto(out, 4)
        image.copyInto(out, 4 + json.size)
        return out
    }

    fun decodeFramePayload(payload: ByteArray): FramePayload {
        require(payload.size >= 4) { "truncated frame payload" }
        val jsonLength = readUInt32BE(payload, 0)
        require(payload.size >= 4 + jsonLength) { "truncated frame payload" }
        val json = JSONObject(String(payload, 4, jsonLength, Charsets.UTF_8))
        return FramePayload(
            metadata = FrameMetadata.fromJson(json),
            image = payload.copyOfRange(4 + jsonLength, payload.size),
        )
    }

    // MARK: Payload models (wire twins of the core's Codable structs)

    data class Hello(
        val version: Int,
        val hostName: String,
        val cameraName: String?,
        val passcode: String? = null,
        /**
         * Viewer → host: frame codecs this viewer can decode ("hevc", "jpeg"). Null , including
         * every payload from before the field , means everything. A device whose HEVC decoders
         * reject the stream (the A12's hardware has no Main10; its software c2 errors on it)
         * rejoins declaring ["jpeg"] and the host serves it JPEG: codec negotiation, not
         * per-chipset whack-a-mole.
         */
        val codecs: List<String>? = null,
        /**
         * Viewer → host: a stable per-install identity, so a watcher that drops and comes back is
         * recognised as the same DEVICE and can resume the control it held (`RelayControlLease`).
         * Null , including every payload from before the field , means the watcher cannot be
         * recognised on return, and its control is released the moment the socket dies, as before.
         */
        val watcherId: String? = null,
        /**
         * Both directions: the sender's [REVISION]. Null, including every payload from before the
         * field, means revision 0.
         */
        val revision: Int? = null,
    ) {
        fun toJson(): JSONObject =
            JSONObject().apply {
                put("version", version)
                put("hostName", hostName)
                cameraName?.let { put("cameraName", it) }
                passcode?.let { put("passcode", it) }
                codecs?.let { put("codecs", org.json.JSONArray(it)) }
                watcherId?.let { put("watcherId", it) }
                revision?.let { put("revision", it) }
            }

        companion object {
            fun fromJson(json: JSONObject): Hello =
                Hello(
                    version = json.getInt("version"),
                    hostName = json.getString("hostName"),
                    cameraName = json.optStringOrNull("cameraName"),
                    passcode = json.optStringOrNull("passcode"),
                    codecs =
                        json.optJSONArray("codecs")?.let { array ->
                            (0 until array.length()).map(array::getString)
                        },
                    watcherId = json.optStringOrNull("watcherId") ?: json.optStringOrNull("watcherID"),
                    revision = json.optIntOrNull("revision"),
                )
        }
    }

    /**
     * Host → viewer ([Kind.LOOK]): the host's monitoring look (twin of the core
     * `NikonMonitorRelayLook`). Payload `[4-byte BE header length][header JSON][cube]`: header
     * keys `builtIn` (built-in look id, absent for an imported cube), `name` (absent exactly when
     * the host's LUT is off) and `size` (cube edge, absent when no cube follows); the cube is
     * `size³` RGB float32 little-endian triplets, red fastest (`index = r + g·size + b·size²`).
     * A host sends the cube whenever its LUT is on, so any viewer can render it.
     */
    class Look(val builtInId: String?, val name: String?, val cubeSize: Int?, cube: FloatArray?) {
        val cube: FloatArray? = cube?.copyOf()

        init {
            require(name != null || (builtInId == null && cubeSize == null && cube == null)) {
                "an off look carries nothing else"
            }
            require((cubeSize == null) == (cube == null)) { "a cube needs its size" }
            if (cubeSize != null) {
                require(cubeSize in CUBE_SIZE_RANGE) { "unsupported cube size $cubeSize" }
                require(cube!!.size == cubeSize * cubeSize * cubeSize * 3) { "a cube needs size³ RGB samples" }
            }
        }

        val isOff: Boolean get() = name == null

        fun encode(): ByteArray {
            val header = JSONObject().apply {
                builtInId?.let { put("builtIn", it) }
                name?.let { put("name", it) }
                cubeSize?.let { put("size", it) }
            }.toString().toByteArray(Charsets.UTF_8)
            val samples = cube ?: FloatArray(0)
            val out = ByteArray(4 + header.size + samples.size * 4)
            writeUInt32BE(out, 0, header.size)
            header.copyInto(out, 4)
            ByteBuffer.wrap(out, 4 + header.size, samples.size * 4).order(ByteOrder.LITTLE_ENDIAN)
                .asFloatBuffer().put(samples)
            return out
        }

        override fun equals(other: Any?): Boolean =
            other is Look && other.builtInId == builtInId && other.name == name &&
                other.cubeSize == cubeSize && other.cube.contentEquals(cube)

        override fun hashCode(): Int =
            listOf(builtInId, name, cubeSize).hashCode() * 31 + (cube?.contentHashCode() ?: 0)

        companion object {
            /** Cube edges every viewer renderer accepts (Android cube textures and CIColorCube stop at 64). */
            val CUBE_SIZE_RANGE: IntRange = 2..64

            /** The host's LUT is off: followers show the ungraded picture. */
            val OFF: Look = Look(null, null, null, null)

            /** Decodes a [Kind.LOOK] payload; throws [IllegalArgumentException] on a malformed one. */
            fun decode(payload: ByteArray): Look {
                require(payload.size >= 4) { "truncated look" }
                val length = readUInt32BE(payload, 0)
                require(length >= 0 && payload.size - 4 >= length) { "truncated look" }
                val json = try {
                    JSONObject(String(payload, 4, length, Charsets.UTF_8))
                } catch (_: JSONException) {
                    throw IllegalArgumentException("malformed look header")
                }
                val body = payload.size - 4 - length
                val name = json.optStringOrNull("name")
                val builtIn = json.optStringOrNull("builtIn")
                val size = json.optIntOrNull("size")
                if (name == null) {
                    require(builtIn == null && size == null && body == 0) { "malformed look header" }
                    return OFF
                }
                if (size == null) {
                    require(body == 0) { "cube bytes without a size" }
                    return Look(builtIn, name, null, null)
                }
                require(size in CUBE_SIZE_RANGE) { "unsupported cube size $size" }
                require(body == size * size * size * 12) { "cube length mismatch" }
                val cube = FloatArray(size * size * size * 3)
                ByteBuffer.wrap(payload, 4 + length, body).order(ByteOrder.LITTLE_ENDIAN)
                    .asFloatBuffer().get(cube)
                return Look(builtIn, name, size, cube)
            }
        }
    }

    data class JoinDenied(val reason: String, val passcodeRequired: Boolean) {
        fun toJson(): JSONObject =
            JSONObject().apply {
                put("reason", reason)
                put("passcodeRequired", passcodeRequired)
            }

        companion object {
            fun fromJson(json: JSONObject): JoinDenied =
                JoinDenied(
                    reason = json.getString("reason"),
                    passcodeRequired = json.getBoolean("passcodeRequired"),
                )
        }
    }

    data class ControlToken(val holderName: String, val holderIsRecipient: Boolean) {
        fun toJson(): JSONObject =
            JSONObject().apply {
                put("holderName", holderName)
                put("holderIsRecipient", holderIsRecipient)
            }

        companion object {
            fun fromJson(json: JSONObject): ControlToken =
                ControlToken(
                    holderName = json.getString("holderName"),
                    holderIsRecipient = json.getBoolean("holderIsRecipient"),
                )
        }
    }

    data class StateValue(val label: String, val value: String)

    data class MediaStatus(
        val gigabytesFree: Int,
        val percentFree: Int,
        val minutesRemaining: Int,
        val estimatedMinutesRemaining: Int? = minutesRemaining,
        val freeBytes: Long? = null,
    )

    /** Host → viewer camera readouts; field-for-field the core's `MonitorRelayState`. */
    // The deployed DTO keeps its public copy API while codecs own presence metadata.
    @ExposedCopyVisibility
    data class State internal constructor(
        val recordState: String,
        val resolutionFrameRate: String,
        val codec: String,
        val media: String,
        val liveFPS: String,
        val cameraBatteryPercent: Int,
        val cameraName: String,
        val lens: String,
        val temperature: String,
        val values: List<StateValue>,
        val mediaStatus: MediaStatus?,
        val isRecording: Boolean,
        val allowsControlRequests: Boolean? = null,
        private val reportedBatteryReading: BatteryReading?,
        private val reportedBatteryExhausted: Boolean?,
        private val readingDeclared: Boolean,
        private val exhaustionDeclared: Boolean,
    ) {
        constructor(
            recordState: String,
            resolutionFrameRate: String,
            codec: String,
            media: String,
            liveFPS: String,
            cameraBatteryPercent: Int,
            cameraName: String,
            lens: String,
            temperature: String,
            values: List<StateValue>,
            mediaStatus: MediaStatus?,
            isRecording: Boolean,
            allowsControlRequests: Boolean? = null,
        ) : this(
            recordState = recordState,
            resolutionFrameRate = resolutionFrameRate,
            codec = codec,
            media = media,
            liveFPS = liveFPS,
            cameraBatteryPercent = cameraBatteryPercent,
            cameraName = cameraName,
            lens = lens,
            temperature = temperature,
            values = values,
            mediaStatus = mediaStatus,
            isRecording = isRecording,
            allowsControlRequests = allowsControlRequests,
            reportedBatteryReading = null, reportedBatteryExhausted = null,
            readingDeclared = false, exhaustionDeclared = false,
        )

        constructor(
            recordState: String,
            resolutionFrameRate: String,
            codec: String,
            media: String,
            liveFPS: String,
            cameraBatteryPercent: Int,
            cameraName: String,
            lens: String,
            temperature: String,
            values: List<StateValue>,
            mediaStatus: MediaStatus?,
            isRecording: Boolean,
            allowsControlRequests: Boolean? = null,
            batteryReading: BatteryReading?, batteryExhausted: Boolean? = null,
        ) : this(
            recordState = recordState,
            resolutionFrameRate = resolutionFrameRate,
            codec = codec,
            media = media,
            liveFPS = liveFPS,
            cameraBatteryPercent = cameraBatteryPercent,
            cameraName = cameraName,
            lens = lens,
            temperature = temperature,
            values = values,
            mediaStatus = mediaStatus,
            isRecording = isRecording,
            allowsControlRequests = allowsControlRequests,
            reportedBatteryReading = batteryReading, reportedBatteryExhausted = batteryExhausted,
            readingDeclared = true, exhaustionDeclared = true,
        )

        val batteryReading: BatteryReading?
            get() = if (readingDeclared) reportedBatteryReading else
                NikonCameraBatteryGauge.gauge(cameraBatteryPercent).batteryReading
        val batteryExhausted: Boolean?
            get() = if (exhaustionDeclared) reportedBatteryExhausted else if (readingDeclared) null else
                NikonCameraBatteryGauge.gauge(cameraBatteryPercent).exhaustion

        fun toJson(): JSONObject =
            JSONObject().apply {
                put("recordState", recordState)
                put("resolutionFrameRate", resolutionFrameRate)
                put("codec", codec)
                put("media", media)
                put("liveFPS", liveFPS)
                put("cameraBatteryPercent", cameraBatteryPercent)
                if (readingDeclared) put("batteryReading", BatteryRelayJSON.encode(batteryReading))
                if (exhaustionDeclared) put("batteryExhausted", batteryExhausted ?: JSONObject.NULL)
                put("cameraName", cameraName)
                put("lens", lens)
                put("temperature", temperature)
                put(
                    "values",
                    JSONArray().apply {
                        values.forEach {
                            put(
                                JSONObject()
                                    .put("label", it.label)
                                    .put("value", it.value)
                            )
                        }
                    },
                )
                mediaStatus?.let {
                    put(
                        "mediaStatus",
                        JSONObject()
                            .put("gigabytesFree", it.gigabytesFree)
                            .put("percentFree", it.percentFree)
                            .put("minutesRemaining", it.minutesRemaining)
                            .put("estimatedMinutesRemaining", it.estimatedMinutesRemaining ?: JSONObject.NULL)
                            .put("freeBytes", it.freeBytes ?: JSONObject.NULL),
                    )
                }
                put("isRecording", isRecording)
                allowsControlRequests?.let { put("allowsControlRequests", it) }
            }

        companion object {
            const val RECORD_STATE_STANDBY = "standby"
            const val RECORD_STATE_RECORDING = "recording"

            fun fromJson(json: JSONObject): State =
                State(
                    recordState = json.getString("recordState"),
                    resolutionFrameRate = json.getString("resolutionFrameRate"),
                    codec = json.getString("codec"),
                    media = json.getString("media"),
                    liveFPS = json.getString("liveFPS"),
                    cameraBatteryPercent = json.getInt("cameraBatteryPercent"),
                    reportedBatteryReading = BatteryRelayJSON.decode(json.opt("batteryReading")),
                    reportedBatteryExhausted = if (json.has("batteryExhausted") && !json.isNull("batteryExhausted")) {
                        val reported = json.get("batteryExhausted")
                        require(reported is Boolean) { "Battery exhaustion is not a boolean" }
                        reported
                    } else null,
                    readingDeclared = json.has("batteryReading"),
                    exhaustionDeclared = json.has("batteryExhausted"),
                    cameraName = json.getString("cameraName"),
                    lens = json.getString("lens"),
                    temperature = json.getString("temperature"),
                    values =
                        json.getJSONArray("values").let { array ->
                            buildList {
                                for (index in 0 until array.length()) {
                                    val entry = array.getJSONObject(index)
                                    add(
                                        StateValue(
                                            entry.getString("label"),
                                            entry.getString("value"),
                                        )
                                    )
                                }
                            }
                        },
                    mediaStatus =
                        json.optJSONObject("mediaStatus")?.let {
                            MediaStatus(
                                gigabytesFree = it.getInt("gigabytesFree"),
                                percentFree = it.getInt("percentFree"),
                                minutesRemaining = it.getInt("minutesRemaining"),
                                estimatedMinutesRemaining = if (it.has("estimatedMinutesRemaining")) {
                                    if (it.isNull("estimatedMinutesRemaining")) null else it.getInt("estimatedMinutesRemaining")
                                } else it.getInt("minutesRemaining"),
                                freeBytes = if (!it.has("freeBytes") || it.isNull("freeBytes")) null else it.getLong("freeBytes").takeIf { bytes -> bytes >= 0 },
                            )
                        },
                    isRecording = json.getBoolean("isRecording"),
                    allowsControlRequests =
                        if (json.has("allowsControlRequests")) {
                            json.getBoolean("allowsControlRequests")
                        } else {
                            null
                        },
                )
        }
    }

    data class Timecode(
        val on: Boolean,
        val hour: Int,
        val minute: Int,
        val second: Int,
        val frame: Int,
    )

    data class FocusBox(val centerX: Int, val centerY: Int, val width: Int, val height: Int)

    data class Focus(
        val coordinateWidth: Int,
        val coordinateHeight: Int,
        val focusResult: Int,
        val subjectDetectionActive: Boolean,
        val trackingAFActive: Boolean,
        val selectedBoxIndex: Int?,
        val boxes: List<FocusBox>,
    )

    data class Sound(
        val peakLeft: Int,
        val peakRight: Int,
        val currentLeft: Int,
        val currentRight: Int,
    )

    /** Per-frame readings; field-for-field the core's `MonitorRelayFrameMetadata`. */
    data class FrameMetadata(
        val timecode: Timecode?,
        val isRecording: Boolean,
        val focus: Focus?,
        val levelRoll: Double?,
        val levelPitch: Double?,
        val sound: Sound?,
        val codec: Int = FrameCodec.JPEG,
        val isKeyframe: Boolean = true,
        val parameterSets: List<ByteArray>? = null,
        /**
         * The body's own orientation for this frame (core `PTPLiveViewRotation` raw value:
         * 0 landscape, 1 grip-up, 2 grip-down, 3 upside down), so a watcher rotates the picture
         * upright exactly like the broadcaster. Optional on the wire , absent, as every host
         * before the field sent, means landscape, which is the historical behavior.
         */
        val rotation: Int? = null,
    ) {
        fun toJson(): JSONObject =
            JSONObject().apply {
                timecode?.let {
                    put(
                        "timecode",
                        JSONObject()
                            .put("on", it.on)
                            .put("hour", it.hour)
                            .put("minute", it.minute)
                            .put("second", it.second)
                            .put("frame", it.frame),
                    )
                }
                put("isRecording", isRecording)
                focus?.let { value ->
                    put(
                        "focus",
                        JSONObject().apply {
                            put("coordinateWidth", value.coordinateWidth)
                            put("coordinateHeight", value.coordinateHeight)
                            put("focusResult", value.focusResult)
                            put("subjectDetectionActive", value.subjectDetectionActive)
                            put("trackingAFActive", value.trackingAFActive)
                            value.selectedBoxIndex?.let { put("selectedBoxIndex", it) }
                            put(
                                "boxes",
                                JSONArray().apply {
                                    value.boxes.forEach {
                                        put(
                                            JSONObject()
                                                .put("centerX", it.centerX)
                                                .put("centerY", it.centerY)
                                                .put("width", it.width)
                                                .put("height", it.height)
                                        )
                                    }
                                },
                            )
                        },
                    )
                }
                levelRoll?.let { put("levelRoll", it) }
                levelPitch?.let { put("levelPitch", it) }
                sound?.let {
                    put(
                        "sound",
                        JSONObject()
                            .put("peakLeft", it.peakLeft)
                            .put("peakRight", it.peakRight)
                            .put("currentLeft", it.currentLeft)
                            .put("currentRight", it.currentRight),
                    )
                }
                put("codec", codec)
                put("isKeyframe", isKeyframe)
                parameterSets?.let { sets ->
                    put(
                        "parameterSets",
                        JSONArray().apply {
                            sets.forEach { put(Base64.getEncoder().encodeToString(it)) }
                        },
                    )
                }
                rotation?.let { put("rotation", it) }
            }

        companion object {
            fun fromJson(json: JSONObject): FrameMetadata =
                FrameMetadata(
                    timecode =
                        json.optJSONObject("timecode")?.let {
                            Timecode(
                                on = it.getBoolean("on"),
                                hour = it.getInt("hour"),
                                minute = it.getInt("minute"),
                                second = it.getInt("second"),
                                frame = it.getInt("frame"),
                            )
                        },
                    isRecording = json.getBoolean("isRecording"),
                    focus =
                        json.optJSONObject("focus")?.let { value ->
                            Focus(
                                coordinateWidth = value.getInt("coordinateWidth"),
                                coordinateHeight = value.getInt("coordinateHeight"),
                                focusResult = value.getInt("focusResult"),
                                subjectDetectionActive =
                                    value.getBoolean("subjectDetectionActive"),
                                trackingAFActive = value.getBoolean("trackingAFActive"),
                                selectedBoxIndex =
                                    if (value.has("selectedBoxIndex")) {
                                        value.getInt("selectedBoxIndex")
                                    } else {
                                        null
                                    },
                                boxes =
                                    value.getJSONArray("boxes").let { array ->
                                        buildList {
                                            for (index in 0 until array.length()) {
                                                val box = array.getJSONObject(index)
                                                add(
                                                    FocusBox(
                                                        centerX = box.getInt("centerX"),
                                                        centerY = box.getInt("centerY"),
                                                        width = box.getInt("width"),
                                                        height = box.getInt("height"),
                                                    )
                                                )
                                            }
                                        }
                                    },
                            )
                        },
                    levelRoll = json.optDoubleOrNull("levelRoll"),
                    levelPitch = json.optDoubleOrNull("levelPitch"),
                    sound =
                        json.optJSONObject("sound")?.let {
                            Sound(
                                peakLeft = it.getInt("peakLeft"),
                                peakRight = it.getInt("peakRight"),
                                currentLeft = it.getInt("currentLeft"),
                                currentRight = it.getInt("currentRight"),
                            )
                        },
                    codec = json.optInt("codec", FrameCodec.JPEG),
                    isKeyframe = json.optBoolean("isKeyframe", true),
                    parameterSets =
                        json.optJSONArray("parameterSets")?.let { array ->
                            buildList {
                                for (index in 0 until array.length()) {
                                    add(Base64.getDecoder().decode(array.getString(index)))
                                }
                            }
                        },
                    rotation = json.optIntOrNull("rotation"),
                )
        }
    }

    /**
     * A viewer camera command , the core's enum-with-associated-values, whose Swift Codable wire
     * form is a single-key object: `{"toggleRecording":{}}`,
     * `{"focusPoint":{"cameraX":…,"cameraY":…,"coordinateWidth":…,"coordinateHeight":…}}`,
     * `{"pickerValue":{"picker":…,"value":…}}`.
     */
    sealed interface Command {
        data object ToggleRecording : Command

        data class FocusPoint(
            val cameraX: Int,
            val cameraY: Int,
            val coordinateWidth: Int,
            val coordinateHeight: Int,
        ) : Command

        data class PickerValue(val picker: String, val value: String) : Command

        fun toJson(): JSONObject =
            when (this) {
                is ToggleRecording -> JSONObject().put("toggleRecording", JSONObject())
                is FocusPoint ->
                    JSONObject()
                        .put(
                            "focusPoint",
                            JSONObject()
                                .put("cameraX", cameraX)
                                .put("cameraY", cameraY)
                                .put("coordinateWidth", coordinateWidth)
                                .put("coordinateHeight", coordinateHeight),
                        )
                is PickerValue ->
                    JSONObject()
                        .put(
                            "pickerValue",
                            JSONObject().put("picker", picker).put("value", value),
                        )
            }

        companion object {
            fun fromJson(json: JSONObject): Command? =
                when {
                    json.has("toggleRecording") -> ToggleRecording
                    json.has("focusPoint") ->
                        json.getJSONObject("focusPoint").let {
                            FocusPoint(
                                cameraX = it.getInt("cameraX"),
                                cameraY = it.getInt("cameraY"),
                                coordinateWidth = it.getInt("coordinateWidth"),
                                coordinateHeight = it.getInt("coordinateHeight"),
                            )
                        }
                    json.has("pickerValue") ->
                        json.getJSONObject("pickerValue").let {
                            PickerValue(it.getString("picker"), it.getString("value"))
                        }
                    else -> null
                }
        }
    }

    internal fun writeUInt32BE(target: ByteArray, offset: Int, value: Int) {
        target[offset] = (value ushr 24).toByte()
        target[offset + 1] = (value ushr 16).toByte()
        target[offset + 2] = (value ushr 8).toByte()
        target[offset + 3] = value.toByte()
    }

    fun readUInt32BE(source: ByteArray, offset: Int): Int =
        ((source[offset].toInt() and 0xFF) shl 24) or
            ((source[offset + 1].toInt() and 0xFF) shl 16) or
            ((source[offset + 2].toInt() and 0xFF) shl 8) or
            (source[offset + 3].toInt() and 0xFF)
}

private fun JSONObject.optStringOrNull(key: String): String? =
    if (has(key) && !isNull(key)) getString(key) else null

private fun JSONObject.optDoubleOrNull(key: String): Double? =
    if (has(key) && !isNull(key)) getDouble(key) else null

private fun JSONObject.optIntOrNull(key: String): Int? =
    if (has(key) && !isNull(key)) getInt(key) else null
