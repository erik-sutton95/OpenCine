package com.opencapture.opencine.dji

import android.content.Context
import com.opencapture.opencine.core.StationCameraRecord
import com.opencapture.opencine.core.StationCommission
import com.opencapture.opencine.core.StationCommissionOutcome
import com.opencapture.opencine.core.StationCommissioner
import com.opencapture.opencine.core.StationHostPath
import com.opencapture.opencine.core.StationNetwork
import com.opencapture.opencine.core.StationRestoreResult
import com.opencapture.opencine.vocabulary.CameraModel
import com.opencapture.opencine.vocabulary.FoundCamera
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/**
 * DJI's [StationCommissioner]: Multiview's Bluetooth pairing, the Nano Wi-Fi wake, the `07/07`
 * identity (with one Wi-Fi wake when its reply is missing), the captured station join and the
 * return to the camera's own access point, over [MultiviewProvisioner]. [hostPath] answers
 * whether this phone's hotspot is up; [log] receives diagnostics, never a password. Which bodies
 * may join and show a picture is [MultiviewCameraPolicy.dji]. Call it from one thread (the
 * coordinator's main thread): its record of open commission links is not synchronized. Swift twin:
 * `DJIStationCommissioner` in `OpenCineDJIApple`.
 */
class DjiStationCommissioner(
    context: Context,
    private val hostPath: StationHostPath,
    private val log: (String) -> Unit = {},
) : StationCommissioner<FoundCamera> {
    private val app = context.applicationContext
    private val open = LinkedHashSet<MultiviewProvisioner>()
    private val joinPolicy: StationJoin.Policy by lazy { StationJoin.Policy.fromCore() }

    override fun record(camera: FoundCamera): StationCameraRecord =
        StationCameraRecord(camera.id, camera.name, camera.modelId, camera.address)

    override suspend fun connect(camera: FoundCamera, progress: (String) -> Unit): StationCommission {
        val client = pair(camera, progress)
        try {
            if (camera.model.family == "nano") {
                progress("Waking camera Wi-Fi")
                val wake = client.exchange(DjiNative.CMD_SESSION_5310).payload.map { it.toInt() and 0xFF }
                if (wake != listOf(1, 0, 0, 0)) {
                    throw MultiviewFailure.Message(
                        "The Nano did not confirm its Wi-Fi wake. Keep it powered on and try again.")
                }
                delay(1_000)
            }
        } catch (error: Throwable) {
            client.close()
            open -= client
            throw error
        }
        return Commission(camera, client)
    }

    /** A paired setup link, opened again after a pairing the camera deferred or a link it dropped. */
    private suspend fun pair(camera: FoundCamera, progress: (String) -> Unit): MultiviewProvisioner =
        CameraLinkRetry.run(
            retries = { it is MultiviewFailure.PairingDeferred || it is MultiviewFailure.LinkDropped },
            wait = { retry, error ->
                val deferred = error is MultiviewFailure.PairingDeferred
                progress(CameraLinkRetry.progress(retry, deferred))
                log("multiview: camera ${if (deferred) "deferred pairing" else "dropped the new link"}; setup retry $retry of 2")
                delay(CameraLinkRetry.PAUSE_MS)
            },
        ) {
            val client = MultiviewProvisioner(app)
            open += client
            try {
                client.connect(camera)
                client
            } catch (error: Throwable) {
                client.close()
                open -= client
                throw error
            }
        }

    override fun closeCommissions() {
        open.toList().forEach { it.close() }
        open.clear()
    }

    override suspend fun restoreAccessPoint(record: StationCameraRecord): StationRestoreResult =
        if (restoreCameraWiFiWithRetry { restoreOnce(record) }) StationRestoreResult.Restored else StationRestoreResult.Failed

    override val scansNetworks: Boolean get() = true

    override suspend fun scanNetworks(
        camera: FoundCamera,
        beforeStationChange: () -> Unit,
        onRestored: (Boolean) -> Unit,
        onFound: (String) -> Unit,
    ) = MultiviewProvisioner(app).scanNetworks(camera, beforeStationChange, onRestored, onFound)

    /** One `07/48 00` over a fresh link; false without the camera's Bluetooth address. */
    private suspend fun restoreOnce(record: StationCameraRecord): Boolean {
        val address = record.deviceAddress
        if (address.isNullOrEmpty()) return false
        val client = MultiviewProvisioner(app)
        return try {
            val model = CameraModel.fromJson(DjiNative.resolveCameraModel(record.modelId ?: -1, record.name, address, true))
            client.connect(FoundCamera(record.id, address, record.name, model, record.modelId), pairingTimeoutMs = 12_000)
            val reply = hex(client.exchange(DjiNative.CMD_MULTICAM_STATION_MODE, "0").payload)
            val accepted = reply == "00" || reply == "0000"
            log("multiview: return camera Wi-Fi accepted=$accepted")
            accepted
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            log("multiview: return camera Wi-Fi failed ${error.javaClass.simpleName}")
            throw error
        } finally {
            client.close()
        }
    }

    /** One camera's Bluetooth setup link while it moves onto the station network. */
    private inner class Commission(
        private val camera: FoundCamera,
        private val client: MultiviewProvisioner,
    ) : StationCommission {
        override suspend fun identity(): ByteArray =
            StationIdentity.read({ kind, timeoutMs -> client.exchange(kind, timeoutMs = timeoutMs).payload }, log)

        override suspend fun join(
            network: StationNetwork,
            identity: ByteArray,
            experimental: Boolean,
            progress: (String) -> Unit,
            verifyOnNetwork: suspend () -> Boolean,
        ): StationCommissionOutcome {
            val outcome = StationJoin(
                ssid = network.ssid, password = network.password, hotspot = network.hotspot,
                hasPreview = camera.hasMultiviewPreview,
                missingRoleQueryE0 = camera.multicamSupport().missingRoleQueryE0,
                experimental = experimental,
                joinRefusal = camera.multicamSupport().joinRefusal,
                policy = joinPolicy,
            ).run(
                identity,
                exchange = { kind, extra, timeoutMs -> client.exchange(kind, extra, timeoutMs).payload },
                send = { client.send(it) },
                status = progress,
                hotspotReady = { hostPath.address(true) != null },
                verifyOnNetwork = verifyOnNetwork,
                log = { log("multiview: $it") },
            )
            return if (outcome == StationJoin.Outcome.VERIFIED) StationCommissionOutcome.VERIFIED else StationCommissionOutcome.JOINED
        }

        override fun close() {
            client.close()
            open -= client
        }
    }
}
