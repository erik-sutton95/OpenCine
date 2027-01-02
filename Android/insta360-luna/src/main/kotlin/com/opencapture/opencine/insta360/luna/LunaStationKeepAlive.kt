package com.opencapture.opencine.insta360.luna

import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withTimeout

/**
 * Keeps a camera on a Wi-Fi or hotspot setup's network (Swift `LunaStationKeepAlive`): firmware
 * v1.2.7 leaves the network about 60 s after each join, so while the control link is open the join
 * is sent again at once and then every [LunaStationWire.KEEP_ALIVE_INTERVAL_MS]
 * ([LunaStationWire.keepAlive]). Only a matching 8232 confirms a renewal. Retry failures
 * while there is time for another answer, then let the owner recover the connection.
 */
internal object LunaStationKeepAlive {
    const val LIFETIME_MS = 60_000L
    const val RESPONSE_MS = 10_000L
    private const val RETRY_MS = 5_000L

    fun needsRenewal(firmware: String?): Boolean = firmware == "1.2.7" || firmware == "v1.2.7"

    /** Runs until cancelled. [send] sends one plain request (code, body) over the control link. */
    suspend fun run(
        network: LunaStationNetwork,
        send: suspend (code: Int, body: ByteArray) -> Unit,
        log: (String) -> Unit,
        intervalMs: Long = LunaStationWire.KEEP_ALIVE_INTERVAL_MS,
        nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
        events: ReceiveChannel<LunaStationEvent>,
        joinedAtMs: Long? = null,
        recover: () -> Unit = {},
    ) {
        require(intervalMs > 0)
        if (network.password.isNotEmpty()) return
        var expires = (joinedAtMs ?: nowMs()) + LIFETIME_MS
        val body = runCatching { LunaStationWire.keepAlive(network.ssid, network.password) }.getOrNull() ?: return
        var failures = 0
        while (currentCoroutineContext().isActive) {
            val started = nowMs()
            if (started + RESPONSE_MS > expires) { recover(); return }
            try {
                // One outstanding command per connection. Allow 8232 to precede the 200.
                while (events.tryReceive().isSuccess) currentCoroutineContext().ensureActive()
                withTimeout(RESPONSE_MS) {
                    send(LunaStationWire.SET_WIFI_CONNECTION_INFO, body)
                    while (true) {
                        val result = (events.receive() as? LunaStationEvent.Result)?.result ?: continue
                        if (result.ssid != network.ssid || !result.answers(network.ssid, "")) continue
                        check(result.outcome == LunaStationWire.JoinResult.Outcome.Joined)
                        break
                    }
                }
                expires = started + LIFETIME_MS
                if (failures > 0) log("luna: station keep-alive answered again")
                failures = 0
            } catch (error: Exception) {
                // A request deadline cancels its own child. Only the owner ends this loop.
                currentCoroutineContext().ensureActive()
                failures += 1
                log("luna: station keep-alive not answered ($failures in a row)")
                if (nowMs() + RETRY_MS + RESPONSE_MS >= expires) { recover(); return }
                delay(RETRY_MS)
                continue
            }
            // Keep the cadence from send to send. Never catch up in a burst after a stall.
            val elapsed = (nowMs() - started).coerceAtLeast(0)
            delay(if (elapsed < intervalMs) intervalMs - elapsed else intervalMs)
        }
    }
}
