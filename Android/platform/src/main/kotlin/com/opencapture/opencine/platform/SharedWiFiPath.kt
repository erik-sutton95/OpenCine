package com.opencapture.opencine.platform

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Handler
import android.os.Looper
import com.opencapture.opencine.core.StationHostPath
import com.opencapture.opencine.core.StationNetwork
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.Socket
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/**
 * The operator's shared IPv4 path (moved from `:dji` so every camera integration and app shares
 * it; `com.opencapture.opencine.dji.SharedWiFi` keeps its API on top). iOS `SharedWiFiPath` plus the host join that
 * `NEHotspotConfiguration` performs there. Local Wi-Fi sockets are bound to the
 * Wi-Fi [Network]; Android otherwise routes LAN traffic over cellular when the
 * Wi-Fi has no internet. The phone's own hotspot uses its tethering interface. Core's
 * [StationHostPath] for the Multiview coordinator and the integrations' station setups.
 *
 * Several connections may share one path (multicam over one network): each joins, binds and
 * releases as its own `owner`, and the join and process binding are let go only when the last
 * owner releases. The calls without an owner keep their single-user meaning. A join through the
 * [StationHostPath] seam holds the path as the station's own owner, so a connection releasing
 * its hold never lets go of the station the coordinator joined; only [release] does.
 */
open class SharedWiFiPath(
    context: Context,
    /** Diagnostics: `(level, code, message)`; never a password. */
    private val log: (String, String, String) -> Unit = { _, _, _ -> },
) : StationHostPath {
    private val app = context.applicationContext
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private val wifi = app.getSystemService(WifiManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private var requested: Network? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var processBound = false
    private val owned = OwnedStationJoin(
        object : StationRequestPort {
            override fun currentSsid(): String? = this@SharedWiFiPath.currentSsid()
            override fun hasAddress(): Boolean = address(false) != null
            override suspend fun request(ssid: String, password: String): Boolean = requestNetwork(ssid, password)
            override fun letGo() = this@SharedWiFiPath.letGo()
        },
        PathHolders(),
    )

    /** The owner a [StationHostPath.join] holds the path as. */
    private val stationOwner = Any()
    @Volatile var hotspot = false

    /** Current station SSID, or null when unknown (location off or not on Wi-Fi). */
    @Suppress("DEPRECATION")
    fun currentSsid(): String? {
        val raw = runCatching { wifi?.connectionInfo?.ssid }.getOrNull() ?: return null
        val name = raw.removeSurrounding("\"")
        return name.takeIf { it.isNotEmpty() && it != "<unknown ssid>" }
    }

    override fun address(hotspot: Boolean): String? = ipv4(hotspot)?.first

    /** [address] on the path's current kind ([hotspot]). */
    fun address(): String? = address(hotspot)

    override fun netmask(hotspot: Boolean): String? = ipv4(hotspot)?.second?.let(::mask)

    /** [netmask] on the path's current kind ([hotspot]). */
    fun netmask(): String? = netmask(hotspot)

    /**
     * [StationHostPath.join]: a hotspot is this phone's own, so its current address is returned
     * without joining; a router's Wi-Fi is joined with [join] as the station's owner and this
     * phone's address there returned, null when it did not join.
     */
    override suspend fun join(network: StationNetwork): String? {
        if (network.hotspot) {
            owned.hold(stationOwner)
            return address(true)
        }
        if (!join(network.ssid, network.password, owner = stationOwner)) return null
        return address(false)
    }

    /**
     * Local Wi-Fi only; the hosting phone never joins its own hotspot. Without an owner this is the
     * single-user join: it lets go of whatever the path held before asking for [ssid].
     */
    suspend fun join(ssid: String, password: String): Boolean {
        if (hotspot) return true
        if (currentSsid() == ssid && address(false) != null) return true
        release()
        return requestNetwork(ssid, password)
    }

    /**
     * [join] for [owner], who then holds the path until [release] with the same owner. It never
     * takes the path from another owner: while one holds it, a join for the same network shares it
     * (even when this phone cannot read its Wi-Fi name) and a join for another network fails; a
     * failed or cancelled join drops nothing another owner holds ([OwnedStationJoin]).
     */
    suspend fun join(ssid: String, password: String, owner: Any): Boolean {
        if (hotspot) {
            owned.hold(owner)
            return true
        }
        return owned.join(ssid, password, owner)
    }

    /** [owner] holds the path without joining it (a member on this phone's own hotspot). */
    fun hold(owner: Any) {
        owned.hold(owner)
    }

    /** The system request for [ssid]: true once joined, else its own request is unregistered. */
    private suspend fun requestNetwork(ssid: String, password: String): Boolean {
        val builder = WifiNetworkSpecifier.Builder().setSsid(ssid)
        if (password.isNotEmpty()) builder.setWpa2Passphrase(password)
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(builder.build())
            .build()
        log("info", "wifi", "request shared Wi-Fi")
        var registered: ConnectivityManager.NetworkCallback? = null
        val network = withTimeoutOrNull(JOIN_TIMEOUT_MS + 5_000L) {
            suspendCancellableCoroutine<Network?> { continuation ->
                val networkCallback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        synchronized(lock) { requested = network }
                        if (continuation.isActive) continuation.resume(network)
                    }

                    override fun onUnavailable() {
                        if (continuation.isActive) continuation.resume(null)
                    }

                    override fun onLost(network: Network) {
                        synchronized(lock) { if (requested == network) requested = null }
                    }
                }
                registered = networkCallback
                synchronized(lock) { callback = networkCallback }
                runCatching {
                    connectivity?.requestNetwork(request, networkCallback, main, JOIN_TIMEOUT_MS)
                }.onFailure { if (continuation.isActive) continuation.resume(null) }
                continuation.invokeOnCancellation { unregister(networkCallback) }
            }
        }
        if (network == null) {
            registered?.let(::unregister)
            return false
        }
        repeat(60) {
            if (address(false) != null) return true
            delay(200)
        }
        return address(false) != null
    }

    /** Unregisters [own] if it is still the path's request; never another join's request. */
    private fun unregister(own: ConnectivityManager.NetworkCallback) {
        val mine = synchronized(lock) {
            (callback === own).also { if (it) { callback = null; requested = null } }
        }
        if (mine) { val _ = runCatching { connectivity?.unregisterNetworkCallback(own) } }
    }

    /** Lets go of the path: the join's request and the process binding, whoever holds them. */
    fun release() {
        owned.releaseAll()
    }

    /**
     * Drops [owner]'s hold. True when no owner holds the path any more, which is then let go
     * (as [release]); false while another owner still uses it.
     */
    fun release(owner: Any): Boolean = owned.release(owner)

    private fun letGo() {
        val (registered, unbind) = synchronized(lock) {
            val current = callback
            val bound = processBound
            callback = null
            requested = null
            processBound = false
            current to bound
        }
        if (unbind) { val _ = runCatching { connectivity?.bindProcessToNetwork(null) } }
        registered?.let { val _ = runCatching { connectivity?.unregisterNetworkCallback(it) } }
    }

    /**
     * Routes the whole process over this path's Wi-Fi until [release], so traffic that cannot bind
     * its own sockets (an HTTP client) reaches hosts on it even when the Wi-Fi has no internet.
     * Never for a hotspot: its clients are reached through the local tethering route.
     */
    fun bindProcess(): Boolean = bind()

    /** [bindProcess] for [owner], who then holds the path until [release] with the same owner. */
    fun bindProcess(owner: Any): Boolean {
        owned.hold(owner)
        return bind()
    }

    private fun bind(): Boolean {
        if (hotspot) return false
        val network = wifiNetwork() ?: return false
        val bound = runCatching { connectivity?.bindProcessToNetwork(network) == true }.getOrDefault(false)
        if (bound) synchronized(lock) { processBound = true }
        return bound
    }

    open fun bindSocket(socket: DatagramSocket) {
        if (!hotspot) wifiNetwork()?.let { val _ = runCatching { it.bindSocket(socket) } }
    }

    open fun bindSocket(socket: Socket) {
        if (!hotspot) wifiNetwork()?.let { val _ = runCatching { it.bindSocket(socket) } }
    }

    open fun isProcessBound(): Boolean = address() != null

    open fun cameraLocalIPv4(): String? = address()

    /** The Wi-Fi [Network] this path uses: the one [join] requested, else the connected Wi-Fi. */
    fun network(): Network? = wifiNetwork()

    /** Address and prefix length on the Wi-Fi ([hotspot] false) or this phone's hotspot. */
    fun addressWithPrefix(hotspot: Boolean = this.hotspot): Pair<String, Int>? = ipv4(hotspot)

    @Suppress("DEPRECATION")
    private fun wifiNetwork(): Network? {
        synchronized(lock) { requested }?.let { return it }
        val manager = connectivity ?: return null
        return manager.allNetworks.firstOrNull { network ->
            val caps = manager.getNetworkCapabilities(network) ?: return@firstOrNull false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                manager.getLinkProperties(network)?.linkAddresses?.any { it.address is Inet4Address } == true
        }
    }

    private fun wifiInterface(): String? =
        wifiNetwork()?.let { connectivity?.getLinkProperties(it)?.interfaceName }

    /** Address and prefix length of the selected path. */
    private fun ipv4(hotspot: Boolean): Pair<String, Int>? {
        if (!hotspot) {
            val network = wifiNetwork() ?: return null
            val link = connectivity?.getLinkProperties(network)?.linkAddresses
                ?.firstOrNull { it.address is Inet4Address } ?: return null
            return link.address.hostAddress?.let { it to link.prefixLength }
        }
        val station = wifiInterface()
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }.getOrNull() ?: return null
        // ponytail: tethering interface names are vendor-specific (Samsung swlan0,
        // AOSP ap0/wlan1). Extend the prefix list when a device reports another.
        for (item in interfaces) {
            val name = item.name ?: continue
            if (name == station || !runCatching { item.isUp }.getOrDefault(false)) continue
            if (HOTSPOT_PREFIXES.none { name.startsWith(it) }) continue
            val address = item.interfaceAddresses.firstOrNull { it.address is Inet4Address } ?: continue
            val host = address.address.hostAddress ?: continue
            return host to address.networkPrefixLength.toInt()
        }
        return null
    }

    companion object {
        private const val JOIN_TIMEOUT_MS = 45_000
        private val HOTSPOT_PREFIXES = listOf("swlan", "ap", "softap", "wlan1", "wigig")

        fun mask(prefix: Int): String {
            val bits = if (prefix <= 0) 0L else (0xFFFFFFFFL shl (32 - prefix.coerceAtMost(32))) and 0xFFFFFFFFL
            return listOf(24, 16, 8, 0).joinToString(".") { ((bits shr it) and 0xFF).toString() }
        }

        /** iOS `SharedWiFiPath.validAddress`: unicast IPv4, not loopback. */
        fun validAddress(value: String): Boolean {
            val parts = value.split(".")
            if (parts.size != 4) return false
            val bytes = parts.map { it.toIntOrNull() ?: return false }
            if (bytes.any { it !in 0..255 }) return false
            return bytes[0] in 1..223 && bytes[0] != 127
        }
    }
}

