package com.opencapture.opencine.appkit

import androidx.compose.ui.res.stringResource
import com.opencapture.opencine.core.CameraNetworkNote
import com.opencapture.opencine.core.RouteKind
import com.opencapture.opencine.core.SavedCamera
import com.opencapture.opencine.core.StationNetwork
import android.content.Intent
import android.content.res.Configuration
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.statusBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.opencapture.monitorui.MonitorCameraAction
import com.opencapture.monitorui.MonitorLinkHealth
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.monitorScrollFade
import com.opencapture.monitorui.MonitorIcon
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The brand words and camera-network naming the station wizard shows (Swift
 * `StationNetworkBrand`): the app's name as Settings lists it, the camera family the 2.4 GHz
 * note names, and the lowercased prefix of the cameras' own access points.
 */
public data class StationNetworkBrand(
    public val appName: String,
    public val cameraFamily: String,
    public val cameraNetworkPrefix: String,
)

/** The network a camera's saved route of this kind uses. */
private fun SavedCamera.network(kind: RouteKind): String? = routes.firstOrNull { it.kind == kind }?.network

/**
 * One route the shared setup chooser offers, as data (Swift `StationSetupRoute`): its kind and,
 * when the host knows better, the live words of its action ("Connect now" once the camera is in
 * reach). Copy for every kind lives in the chooser so each app reads the same.
 */
public data class StationSetupRoute(
    public val kind: RouteKind,
    public val actionTitle: String? = null,
    public val enabled: Boolean = true,
) {
    public companion object {
        /** Wi-Fi and Hotspot: what a station-network host offers. */
        public val STATION_NETWORKS: List<StationSetupRoute> =
            listOf(StationSetupRoute(RouteKind.INFRASTRUCTURE_NETWORK), StationSetupRoute(RouteKind.PHONE_HOTSPOT))
    }
}

/** Shared copy for one route kind: option id, title, body, tag and default action. */
private data class StationRouteCopy(val id: String, val title: String, val body: String, val tag: String, val action: String)

private fun stationRouteCopy(kind: RouteKind): StationRouteCopy = when (kind) {
    RouteKind.INFRASTRUCTURE_NETWORK -> StationRouteCopy("wifi", "Wi-Fi",
        "A router, venue network or another device’s hotspot. Cameras and this phone join the same Wi-Fi.",
        "Best for studios and several cameras", "Choose Wi-Fi")
    RouteKind.PHONE_HOTSPOT -> StationRouteCopy("phoneHotspot", "Hotspot",
        "This phone’s hotspot. Works anywhere you have mobile data.", "Best on the move", "Choose hotspot")
    RouteKind.CAMERA_ACCESS_POINT -> StationRouteCopy("cameraAccessPoint", "Camera Wi-Fi",
        "This phone joins the camera’s own Wi-Fi. No router or hotspot needed.",
        "Best in the field with one camera", "Choose camera Wi-Fi")
    RouteKind.USB -> StationRouteCopy("usb", "USB-C",
        "Plug the camera straight into this phone. Nothing to set up.", "Best for a fixed rig", "Choose USB-C")
    RouteKind.CAPTURE_DEVICE -> StationRouteCopy("captureDevice", "HDMI capture",
        "A USB HDMI capture device on this phone. Picture only, no camera control.",
        "Best when the camera has no network", "Choose HDMI capture")
}

/** The order every app lists its routes in: shared networks first, then the host's own. */
private val STATION_ROUTE_ORDER = listOf(
    RouteKind.INFRASTRUCTURE_NETWORK, RouteKind.PHONE_HOTSPOT, RouteKind.CAMERA_ACCESS_POINT, RouteKind.USB,
    RouteKind.CAPTURE_DEVICE,
)

/**
 * Host copy and supported station routes; scanning, passwords and joining remain in the app.
 * [routes] are the kinds this host offers (Wi-Fi and Hotspot by default); a host adds its own,
 * such as USB-C or the camera's Wi-Fi, as data and keeps what each one does. [cable] is what the
 * phone sees on its cable before any prompt; it sets the options' badges ([RouteBadges]).
 */
public fun stationSetupChooser(
    camera: SavedCamera?,
    routes: List<StationSetupRoute> = StationSetupRoute.STATION_NETWORKS,
    notice: AddSetupNotice? = null,
    cable: CableSight = CableSight.UNKNOWN,
): AddSetupChooser {
    fun detail(kind: RouteKind, body: String, tag: String): String =
        listOfNotNull(camera?.network(kind)?.let { "Added · $it" }, body, tag).joinToString("\n")
    val options = STATION_ROUTE_ORDER.mapNotNull { kind ->
        val route = routes.firstOrNull { it.kind == kind } ?: return@mapNotNull null
        val copy = stationRouteCopy(kind)
        AddSetupOption(
            copy.id, kind, copy.title, detail(kind, copy.body, copy.tag), route.actionTitle ?: copy.action, route.enabled,
            RouteBadges.badge(kind, cable),
        )
    }
    return AddSetupChooser(
        title = if (camera == null) "How will your cameras connect?" else "How should this camera connect?",
        detail = camera?.let { listOf(it.displayName, it.model).filter(String::isNotEmpty).joinToString(" · ") }.orEmpty(),
        options = options,
        footer = when {
            camera == null -> "Choose the shared network before adding cameras. Saved passwords stay on this phone."
            options.any { it.kind == RouteKind.CAMERA_ACCESS_POINT } -> "Switch setups from the camera’s chips at any time."
            else -> "Camera Wi-Fi stays available. Switch setups from the camera’s chips at any time."
        },
        identifierPrefix = "stationSetup",
        notice = notice,
    )
}

/** iOS `StationNetworkSetupView.Page`; an empty path is the choose page. */
public sealed interface StationSetupPage {
    public data object Networks : StationSetupPage
    public data object Hotspot : StationSetupPage
    public data class Password(public val ssid: String) : StationSetupPage
}

/** One landscape column; null lays the whole page out in one column. */
private enum class SetupSide { LEADING, TRAILING }

/**
 * Shared station-network wizard for Multiview and a saved camera's Add setup (iOS
 * `StationNetworkSetupView`, 1:1). Callers supply radio work and persist only a confirmed
 * network. [scan] is null when the camera is not nearby over Bluetooth. [startPage] reopens a
 * failed setup on its password or hotspot page. [cameraSsids] are camera access points, never
 * offered as a shared network. [lockedNetwork] shows Multiview's Shared Wi-Fi page while cameras
 * use it. [wifiNameAccess] is the app's location gate for this phone's Wi-Fi name.
 * [cameraScansNetworks] is false for a camera that cannot list networks at all: Nearby says so
 * instead of asking for the camera to be turned on. [networkSecured] says whether a network needs
 * a password (null when unknown); without it the phone's current network decides
 * ([currentNetworkSecured]), as every app does. [cameraNotes] is what the cameras being set up need
 * from the network, first on the checklist.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
public fun StationNetworkSetup(
    brand: StationNetworkBrand,
    wifiNameAccess: PermissionGate,
    savedNetworks: List<StationNetwork>,
    currentSsid: () -> String?,
    hotspotActive: () -> Boolean,
    scan: (suspend ((String) -> Unit) -> Unit)?,
    connect: suspend (StationNetwork) -> String?,
    cancel: () -> Unit,
    complete: () -> Unit,
    lockedNetwork: StationNetwork? = null,
    warning: String? = null,
    camera: SavedCamera? = null,
    cameraSsids: Set<String> = emptySet(),
    startPage: StationSetupPage? = null,
    cameraScansNetworks: Boolean = true,
    networkSecured: ((String) -> Boolean?)? = null,
    cameraNotes: List<CameraNetworkNote> = emptyList(),
) {
    val context = LocalContext.current
    // The keyboard must not replace the focused field by changing the form layout.
    val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val scope = rememberCoroutineScope()
    val latestScan by rememberUpdatedState(scan)
    val path = remember { mutableStateListOf<StationSetupPage>().apply { startPage?.let { add(it) } } }
    val top = path.lastOrNull()
    var current by remember { mutableStateOf<String?>(null) }
    var locationHint by remember { mutableStateOf<Pair<String, String>?>(null) }
    var hotspotDetected by remember { mutableStateOf(false) }
    var password by remember { mutableStateOf("") }
    /** The password page's network and its security (null: unknown). */
    var security by remember { mutableStateOf<Pair<String, Boolean?>?>(null) }
    var bandNote by remember { mutableStateOf<String?>(null) }
    fun securedFor(ssid: String): Boolean? = security?.takeIf { it.first == ssid }?.second
    var hotspotName by remember { mutableStateOf("") }
    var hotspotPassword by remember { mutableStateOf("") }
    var hotspotTouched by remember { mutableStateOf(false) }
    var reveal by remember { mutableStateOf(false) }
    var otherNetwork by remember { mutableStateOf(false) }
    var otherName by remember { mutableStateOf("") }
    val found = remember { mutableStateListOf<String>() }
    var scanJob by remember { mutableStateOf<Job?>(null) }
    var scanFinished by remember { mutableStateOf(false) }
    var scanFailed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scanning = scanJob != null
    val warningColor = MonitorLinkHealth.watch
    val good = MonitorLinkHealth.stable

    fun isCameraNetwork(name: String) =
        name.startsWith(brand.cameraNetworkPrefix, ignoreCase = true) ||
            name == camera?.network(RouteKind.CAMERA_ACCESS_POINT) || name in cameraSsids
    fun storedPassword(ssid: String, hotspot: Boolean) =
        savedNetworks.lastOrNull { it.hotspot == hotspot && it.ssid == ssid }?.password
    val networkHint =
        if (camera == null) "This phone joins first. Every camera you add will use the same Wi-Fi."
        else "The camera and this phone must be on the same Wi-Fi."
    // Saved on this phone with passwords; the store holds no password-less entries.
    val saved = savedNetworks.filter { !it.hotspot }.map { it.ssid }.distinct()
        .filter { it != current && !isCameraNetwork(it) }
    fun hasPassword(ssid: String) = storedPassword(ssid, false) != null
    // The camera sees this phone's hotspot. One phone-like network is taken as this phone's
    // until the operator types.
    val phones = found.filter {
        listOf("iphone", "ipad", "android", "galaxy", "pixel").any { token -> it.contains(token, ignoreCase = true) }
    }

    fun prefill(next: StationSetupPage) {
        reveal = false
        when (next) {
            is StationSetupPage.Password -> password = storedPassword(next.ssid, false).orEmpty()
            StationSetupPage.Hotspot -> if (hotspotName.isEmpty()) {
                // A hotspot saved by Multiview or another camera is this same phone's.
                val cameraHotspot = camera?.network(RouteKind.PHONE_HOTSPOT)
                val known = cameraHotspot?.let { name -> savedNetworks.lastOrNull { it.hotspot && it.ssid == name } }
                    ?: savedNetworks.lastOrNull { it.hotspot }
                hotspotName = known?.ssid ?: cameraHotspot.orEmpty()
                hotspotPassword = known?.password.orEmpty()
            }
            StationSetupPage.Networks -> Unit
        }
    }
    fun open(next: StationSetupPage) {
        prefill(next)
        error = null
        path += next
    }
    fun suggestHotspot() {
        if (hotspotTouched || hotspotName.isNotEmpty() || phones.size != 1) return
        hotspotName = phones.single()
        hotspotPassword = storedPassword(hotspotName, true) ?: hotspotPassword
    }
    fun startScan() {
        val scanner = latestScan
        if (scanner == null || scanJob != null || scanFinished || working || lockedNetwork != null) return
        scanFailed = false
        val job = scope.launch(start = CoroutineStart.LAZY) {
            try {
                scanner { name ->
                    if (!working && name !in found && !isCameraNetwork(name)) {
                        found += name
                        suggestHotspot()
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                scanFailed = true
            } finally {
                scanFinished = !scanFailed
                scanJob = null
            }
        }
        scanJob = job
        job.start()
    }
    fun rescan() {
        scanFinished = false
        startScan()
    }
    /** Saving starts a Bluetooth connect, so a running scan first returns the camera to its own Wi-Fi. */
    fun finish(close: () -> Unit, action: suspend () -> Boolean) {
        if (working) return
        working = true
        scope.launch {
            try {
                scanJob?.cancelAndJoin()
                if (action()) close()
            } finally {
                working = false
            }
        }
    }
    fun dismiss() = finish(cancel) { true }
    fun submit(network: StationNetwork) = finish(complete) {
        error = connect(network)
        error == null
    }
    fun settings(intent: Intent) = context.startActivity(intent)

    LaunchedEffect(Unit) { path.toList().forEach(::prefill) }
    // Wi-Fi scans the moment it opens; Hotspot only when it needs the name.
    LaunchedEffect(top) {
        if (top == StationSetupPage.Networks || (top == StationSetupPage.Hotspot && hotspotName.isEmpty())) startScan()
    }
    LaunchedEffect(Unit) {
        while (true) {
            val permitted = wifiNameAccess.granted
            val located = DiscoveryPermissions.locationServicesOn(context)
            val ssid = currentSsid()
            current = ssid?.takeUnless(::isCameraNetwork)
            locationHint = when {
                ssid != null -> null
                !permitted && wifiNameAccess.needsSettings -> "Allow Location to show this phone’s Wi-Fi" to
                    "Settings › Apps › ${brand.appName} › Permissions › Location, with Use precise location on. Only the Wi-Fi name is used."
                !permitted -> "Allow Location to show this phone’s Wi-Fi" to
                    "Tap to allow precise location. Only the Wi-Fi name is used."
                !located -> "Turn on Location to show this phone’s Wi-Fi" to
                    "Settings › Location. Only the Wi-Fi name is used."
                else -> null
            }
            hotspotDetected = hotspotActive()
            delay(1_000)
        }
    }
    DisposableEffect(Unit) { onDispose { scanJob?.cancel() } }

    fun back() {
        when {
            working -> Unit
            lockedNetwork != null -> complete()
            path.isNotEmpty() -> { path.removeAt(path.lastIndex); error = null }
            // iOS keeps the sheet from being swiped away while the camera scans.
            !scanning -> dismiss()
        }
    }

    // --- Pieces bound to wizard state ---

    @Composable
    fun networkRow(name: String, detail: String? = null, detailColor: Color? = null) = SetupRow(
        MonitorIcon.WIFI, name, detail, detailColor = detailColor, lock = true,
        modifier = Modifier.setupClickable(!working) { open(StationSetupPage.Password(name)) }
            .testTag("stationSetup.network.$name"),
    )

    @Composable
    fun columns(side: SetupSide?, spacing: Dp, leading: @Composable () -> Unit, trailing: @Composable () -> Unit) {
        when (side) {
            SetupSide.LEADING -> leading()
            SetupSide.TRAILING -> trailing()
            null -> Column(verticalArrangement = Arrangement.spacedBy(spacing)) { leading(); trailing() }
        }
    }

    // --- Choose ---

    @Composable
    fun choosePage() {
        AddSetupChooserView(
            chooser = stationSetupChooser(camera).let { chooser ->
                chooser.copy(options = chooser.options.map { it.copy(enabled = !working) })
            },
            onSelect = { open(if (it.kind == RouteKind.INFRASTRUCTURE_NETWORK) StationSetupPage.Networks else StationSetupPage.Hotspot) },
            horizontal = landscape,
        )
    }

    // --- Wi-Fi ---

    @Composable
    fun networksPage(side: SetupSide?) = columns(side, 7.dp, {
        Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
            if (!landscape) {
                Text(stringResource(R.string.appkit_choose_the_network), style = setupFont(22f, FontWeight.SemiBold))
                SetupHint(networkHint, Modifier.padding(bottom = 8.dp))
            }
            val here = current
            val hint = locationHint
            if (here != null || hint != null) {
                SetupSectionHeader(stringResource(R.string.appkit_this_phone_is_on), Modifier.testTag("stationSetup.currentHeader"))
                SetupGroup {
                    if (here != null) {
                        networkRow(here, if (hasPassword(here)) stringResource(R.string.appkit_connected_password_saved) else stringResource(R.string.appkit_connected), good)
                    } else if (hint != null) {
                        SetupRow(MonitorIcon.WIFI, hint.first, hint.second,
                            modifier = Modifier.setupClickable(!working) {
                                if (!wifiNameAccess.granted) wifiNameAccess.request()
                                else settings(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                            }.testTag("stationSetup.locationHint"))
                    }
                }
            }
            if (saved.isNotEmpty()) {
                SetupSectionHeader(stringResource(R.string.appkit_saved_on_this_phone), Modifier.padding(top = 6.dp))
                SetupGroup {
                    saved.forEachIndexed { index, name ->
                        if (index > 0) SetupDivider()
                        networkRow(name, if (hasPassword(name)) stringResource(R.string.appkit_password_saved) else null)
                    }
                }
            }
        }
    }, {
        Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
            // Same height as SetupSectionHeader; Scan again keeps its 44 dp target past the row.
            Box(
                Modifier.padding(top = if (landscape) 0.dp else 6.dp).fillMaxWidth().height(SETUP_HEADER_HEIGHT)
                    .testTag("stationSetup.nearbyHeader"),
            ) {
                Row(Modifier.align(Alignment.CenterStart), horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    SetupSection(stringResource(R.string.appkit_nearby))
                    if (scanning) SetupSpinner(12.dp)
                }
                if (!scanning && scan != null) {
                    Box(
                        Modifier.align(Alignment.CenterEnd).wrapContentHeight(unbounded = true).heightIn(min = 44.dp)
                            .setupClickable(!working, ::rescan).testTag("stationSetup.rescan"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(stringResource(R.string.appkit_scan_again), style = setupFont(12f, FontWeight.SemiBold))
                    }
                }
            }
            SetupGroup {
                val nearby = found.filter { it !in saved && it != current }
                nearby.forEachIndexed { index, name ->
                    if (index > 0) SetupDivider()
                    networkRow(name, if (hasPassword(name)) stringResource(R.string.appkit_password_saved) else null)
                }
                if (scan == null || scanning || nearby.isEmpty()) {
                    if (nearby.isNotEmpty()) SetupDivider()
                    val (title, detail) = nearbyScanStatus(scanning, scan != null, cameraScansNetworks, scanFailed)
                    SetupRow(
                        if (scanning) null else MonitorIcon.SCAN, title, detail,
                        progress = scanning, chevron = false, modifier = Modifier.testTag("stationSetup.scanStatus"),
                    )
                }
            }
            if (landscape) SetupHint(networkHint, Modifier.padding(top = 4.dp))
        }
    })

    @Composable
    fun passwordPage(ssid: String, side: SetupSide?) {
        val summary: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SetupSectionHeader(stringResource(R.string.appkit_network))
                Row(
                    Modifier.fillMaxWidth().setupCard().padding(horizontal = 16.dp, vertical = 13.dp)
                        .semantics(mergeDescendants = true) {}.testTag("stationSetup.networkSummary"),
                    horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(38.dp).background(MonitorPalette.accent.copy(alpha = .14f), RoundedCornerShape(10.dp)),
                        contentAlignment = Alignment.Center) {
                        MonitorIcon(MonitorIcon.WIFI, null, Modifier.size(19.dp), MonitorPalette.accent)
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(ssid, style = setupFont(16f, FontWeight.SemiBold))
                        Text(if (ssid == current) stringResource(R.string.appkit_this_phone_s_current_network) else stringResource(R.string.appkit_this_phone_joins_it_too),
                            color = MonitorPalette.muted, style = setupFont(11.5f))
                    }
                }
                bandNote?.let {
                    Text(it, Modifier.testTag("stationSetup.bandNote"), color = warningColor, style = setupFont(11.5f))
                }
            }
        }
        val checklist: @Composable () -> Unit = {
            Column(
                Modifier.fillMaxWidth().setupCard().padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(13.dp),
            ) {
                SetupSection(stringResource(R.string.appkit_before_you_connect))
                cameraNotes.forEach { SetupCheck(it.title, if (landscape) null else it.detail) }
                SetupCheck(stringResource(R.string.appkit_wpa2_or_wpa2_wpa3_mixed), if (landscape) null else stringResource(R.string.appkit_wpa3_only_networks_can_refuse_some))
                SetupCheck(stringResource(R.string.appkit_devices_can_see_each_other), if (landscape) null else stringResource(R.string.appkit_guest_networks_with_client_isolation_block))
                SetupCheck(stringResource(R.string.appkit_camera_within_range), if (landscape) null else stringResource(R.string.appkit_the_camera_leaves_its_own_wi))
            }
        }
        LaunchedEffect(ssid) {
            val current = (networkSecured ?: { name -> currentNetworkSecured(context, name) })(ssid)
            security = ssid to stationNetworkSecurity(ssid, savedNetworks, current)
            bandNote = stationBandNote(currentNetworkFrequency(context, ssid))
        }
        val field: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SetupSecureField(stringResource(R.string.appkit_password), password, reveal, !working, "stationSetup.password", { reveal = !reveal }) { password = it }
                stationPasswordNote(password, securedFor(ssid))?.let {
                    Box(Modifier.testTag("stationSetup.passwordNote")) { SetupHint(it) }
                }
                SetupHint(stringResource(R.string.appkit_saved_on_this_phone_multiview_can))
            }
        }
        // Portrait keeps the password under the network, above the checklist.
        if (side == null) {
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) { summary(); field(); checklist() }
        } else {
            columns(side, 10.dp, { Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { summary(); checklist() } }, field)
        }
    }

    // --- Hotspot ---

    @Composable
    fun hotspotPage(side: SetupSide?) {
        val tint = if (hotspotDetected) good else warningColor
        val status: @Composable () -> Unit = {
            Row(
                Modifier.fillMaxWidth().background(tint.copy(alpha = .1f), RoundedCornerShape(12.dp))
                    .border(1.dp, tint.copy(alpha = .3f), RoundedCornerShape(12.dp))
                    .padding(horizontal = 14.dp, vertical = 12.dp).testTag("stationSetup.hotspotStatus"),
                horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
            ) {
                MonitorIcon(if (hotspotDetected) MonitorIcon.RADIO else MonitorIcon.TRIANGLE_ALERT, null, Modifier.size(18.dp), tint)
                Text(
                    if (hotspotDetected) stringResource(R.string.appkit_hotspot_is_on) else stringResource(R.string.appkit_hotspot_not_detected_yet_it_can),
                    color = tint, style = setupFont(13f, FontWeight.SemiBold),
                )
            }
        }
        val checklist: @Composable () -> Unit = {
            Column(Modifier.fillMaxWidth().setupCard().padding(16.dp), verticalArrangement = Arrangement.spacedBy(13.dp)) {
                SetupSection(stringResource(R.string.appkit_in_settings_hotspot))
                SetupNumbered(1, stringResource(R.string.appkit_turn_on_hotspot), if (landscape) null else stringResource(R.string.appkit_lets_the_camera_join_this_phone))
                SetupNumbered(2, stringResource(R.string.appkit_use_the_2_4_ghz_band), if (landscape) null else stringResource(R.string.appkit_every_x_camera_supports_2_4, brand.cameraFamily))
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(RoundedCornerShape(12.dp)).background(MonitorPalette.tile)
                        .setupClickable(!working) { settings(Intent(Settings.ACTION_WIRELESS_SETTINGS)) },
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    MonitorIcon(MonitorIcon.SETTINGS, null, Modifier.size(16.dp), MonitorPalette.text)
                    Text(stringResource(R.string.appkit_open_settings), style = setupFont(13.5f, FontWeight.SemiBold))
                }
            }
        }
        val name: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SetupSectionHeader(stringResource(R.string.appkit_hotspot_name))
                SetupInput(
                    hotspotName, { hotspotTouched = true; hotspotName = it }, stringResource(R.string.appkit_hotspot_name_2), !working,
                    Modifier.testTag("stationSetup.hotspotName").semantics { contentDescription = "Hotspot name" },
                )
                if (phones.size > 1 || (phones.size == 1 && phones.single() != hotspotName)) {
                    val chips = rememberScrollState()
                    Row(
                        Modifier.monitorScrollFade(chips, vertical = false).horizontalScroll(chips),
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        phones.forEach { phone ->
                            Box(
                                Modifier.padding(vertical = 5.dp).heightIn(min = 34.dp).clip(RoundedCornerShape(9.dp))
                                    .background(MonitorPalette.tile)
                                    .setupClickable(!working) { hotspotTouched = true; hotspotName = phone }
                                    .padding(horizontal = 12.dp),
                                contentAlignment = Alignment.Center,
                            ) { Text(phone, style = setupFont(12f, FontWeight.SemiBold)) }
                        }
                    }
                }
                if (scanning && hotspotName.isEmpty()) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        SetupSpinner(12.dp)
                        SetupHint(stringResource(R.string.appkit_the_camera_is_looking_for_this))
                    }
                } else if (!landscape) {
                    SetupHint(stringResource(R.string.appkit_the_network_name_shown_in_settings))
                }
            }
        }
        val pass: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SetupSecureField(stringResource(R.string.appkit_hotspot_password), hotspotPassword, reveal, !working, "stationSetup.hotspotPassword",
                    { reveal = !reveal }) { hotspotPassword = it }
                if (!landscape) {
                    SetupHint(stringResource(R.string.appkit_android_keeps_it_private_copy_it))
                }
            }
        }
        if (side != null) {
            columns(side, 10.dp, {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        SetupSectionHeader(stringResource(R.string.appkit_this_phone_s_hotspot))
                        status()
                    }
                    checklist()
                }
            }, {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { name(); pass() }
            })
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) { status(); checklist(); name(); pass() }
        }
    }

    @Composable
    fun content(page: StationSetupPage?, side: SetupSide?) {
        when (page) {
            null -> choosePage()
            StationSetupPage.Networks -> networksPage(side)
            is StationSetupPage.Password -> passwordPage(page.ssid, side)
            StationSetupPage.Hotspot -> hotspotPage(side)
        }
    }

    /** The scrolling form: the whole page in portrait, the trailing column in landscape. */
    @Composable
    fun form(page: StationSetupPage?, side: SetupSide?, inset: Dp, modifier: Modifier) {
        val scroll = rememberScrollState()
        Column(
            modifier.fillMaxWidth().monitorScrollFade(scroll).verticalScroll(scroll)
                .padding(start = inset, end = inset, top = 8.dp, bottom = 16.dp).testTag("stationSetup.form"),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            content(page, side)
            if (working) {
                Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    SetupSpinner(20.dp)
                    Text(if (scanning) stringResource(R.string.appkit_finishing_camera_scan) else stringResource(R.string.appkit_connecting), color = MonitorPalette.muted,
                        style = setupFont(15f))
                }
            }
            (error ?: warning)?.let {
                Text(it, color = warningColor, style = setupFont(13f), modifier = Modifier.testTag("stationSetup.error"))
            }
        }
    }

    /** Connect / Other network, pinned under the form above the safe area or keyboard. */
    @Composable
    fun footer(page: StationSetupPage?, inset: Dp) {
        if (page == null) return
        Box(Modifier.fillMaxWidth().padding(start = inset, end = inset, top = 8.dp, bottom = 16.dp)) {
            when (page) {
                StationSetupPage.Networks -> SetupRow(
                    MonitorIcon.PLUS, stringResource(R.string.appkit_other_network), null,
                    modifier = Modifier.setupCard().setupClickable(!working) { otherName = ""; otherNetwork = true }
                        .testTag("stationSetup.otherNetwork"),
                )
                is StationSetupPage.Password -> MonitorCameraAction(
                    stringResource(R.string.appkit_connect_over_wi_fi), primary = true,
                    enabled = !working && validStationCredentials(page.ssid, password, hotspot = false, secured = securedFor(page.ssid)),
                    contentDescription = stringResource(R.string.appkit_connect_over_wi_fi),
                    onClick = { submit(StationNetwork(page.ssid, password, false)) },
                    modifier = Modifier.fillMaxWidth().testTag("stationSetup.connect"),
                )
                StationSetupPage.Hotspot -> {
                    val trimmed = hotspotName.trim()
                    MonitorCameraAction(
                        stringResource(R.string.appkit_connect_over_hotspot), primary = true,
                        enabled = !working && validStationCredentials(trimmed, hotspotPassword, hotspot = true),
                        contentDescription = stringResource(R.string.appkit_connect_over_hotspot),
                        onClick = { submit(StationNetwork(trimmed, hotspotPassword, true)) },
                        modifier = Modifier.fillMaxWidth().testTag("stationSetup.connect"),
                    )
                }
            }
        }
    }

    Dialog(
        onDismissRequest = ::back,
        properties = DialogProperties(usePlatformDefaultWidth = false, dismissOnClickOutside = false, decorFitsSystemWindows = false),
    ) {
        BackHandler(onBack = ::back)
        // iOS large sheet: portrait floats below the status bar with rounded top corners and a
        // grabber; landscape covers the screen.
        Column(Modifier.fillMaxSize()) {
            // The sheet starts under the status bar area even when the app hides the bar.
            if (!landscape) Spacer(Modifier.windowInsetsTopHeight(WindowInsets.statusBarsIgnoringVisibility.union(WindowInsets.displayCutout)))
            Column(
                Modifier.fillMaxSize()
                    .clip(if (landscape) RoundedCornerShape(0.dp) else RoundedCornerShape(topStart = 38.dp, topEnd = 38.dp))
                    // Shared Wi-Fi is Multiview's own sheet on the app background.
                    .background(if (lockedNetwork != null) MonitorPalette.background else SETUP_PAGE_BACKGROUND)
                    // Safe drawing includes the keyboard, so the pinned footer rides above it.
                    .windowInsetsPadding(
                        if (landscape) WindowInsets.safeDrawing
                        else WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom),
                    )
                    .testTag(if (camera == null) "multiview.networkSetup" else "addSetup"),
            ) {
                if (!landscape) {
                    Box(Modifier.fillMaxWidth().padding(top = 5.dp), contentAlignment = Alignment.Center) {
                        Box(Modifier.size(36.dp, 5.dp).background(Color.White.copy(alpha = .3f), CircleShape))
                    }
                }
                val title = when {
                    lockedNetwork != null -> "Shared Wi-Fi"
                    top == null -> if (camera == null) "Connect your cameras" else "Add setup"
                    top == StationSetupPage.Hotspot -> "Hotspot"
                    else -> "Wi-Fi"
                }
                SetupNavigationBar(
                    title,
                    leading = when {
                        lockedNetwork != null -> null
                        top == null -> SetupBarAction.Cancel
                        else -> SetupBarAction.Back
                    },
                    trailingDone = lockedNetwork != null,
                    enabled = !working,
                    onLeading = { if (top == null) dismiss() else back() },
                    onDone = complete,
                )
                val inset = if (landscape) 24.dp else 18.dp
                when {
                    // iOS centers the leading-aligned block when it is narrower than the page.
                    lockedNetwork != null -> Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.TopCenter) {
                        Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                                MonitorIcon(MonitorIcon.WIFI, null, Modifier.size(20.dp), MonitorPalette.text)
                                Text(lockedNetwork.ssid, style = setupFont(15f))
                            }
                            Text(stringResource(R.string.appkit_cameras_are_using_this_network_remove),
                                color = MonitorPalette.muted, style = setupFont(15f))
                        }
                    }
                    landscape && top != null -> Row(
                        Modifier.weight(1f).padding(horizontal = 24.dp),
                        horizontalArrangement = Arrangement.spacedBy(if (top == StationSetupPage.Networks) 16.dp else 14.dp),
                    ) {
                        // Landscape: the leading column stays put; only the form column scrolls,
                        // with Connect / Other network pinned beneath it.
                        // ponytail: scrolls only if it overflows (long saved list, keyboard up).
                        val leading = rememberScrollState()
                        Column(Modifier.weight(1f).fillMaxHeight().verticalScroll(leading).padding(top = 8.dp, bottom = 16.dp)) {
                            content(top, SetupSide.LEADING)
                        }
                        Column(Modifier.weight(1f).fillMaxHeight()) {
                            form(top, SetupSide.TRAILING, 0.dp, Modifier.weight(1f))
                            footer(top, 0.dp)
                        }
                    }
                    else -> {
                        form(top, null, inset, Modifier.weight(1f))
                        footer(top, inset)
                    }
                }
            }
        }
    }
    if (otherNetwork) Dialog(onDismissRequest = { otherNetwork = false }) {
        val focus = remember { FocusRequester() }
        LaunchedEffect(Unit) { focus.requestFocus() }
        // iOS alert: centered title, one field, Cancel and Next capsules.
        Column(
            Modifier.widthIn(max = 300.dp).fillMaxWidth().clip(RoundedCornerShape(34.dp)).background(SETUP_ALERT_BACKGROUND)
                .padding(horizontal = 16.dp, vertical = 20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp), horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(stringResource(R.string.appkit_other_network_2), style = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = MonitorPalette.text))
            SetupInput(otherName, { otherName = it }, stringResource(R.string.appkit_network_name), true,
                Modifier.focusRequester(focus).semantics { contentDescription = "Network name" }, capsule = true)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SetupAlertButton(stringResource(R.string.appkit_cancel), Modifier.weight(1f)) { otherNetwork = false }
                SetupAlertButton(stringResource(R.string.appkit_next), Modifier.weight(1f)) {
                    otherNetwork = false
                    val name = otherName.trim()
                    if (name.isNotEmpty()) open(StationSetupPage.Password(name))
                }
            }
        }
    }
}

/**
 * The Nearby section's status row (title, detail): scanning, a camera that cannot list networks,
 * one that is not nearby, or an empty or failed scan.
 */
internal fun nearbyScanStatus(scanning: Boolean, scanAvailable: Boolean, cameraScansNetworks: Boolean, scanFailed: Boolean): Pair<String, String?> = when {
    scanning -> "The camera is looking for networks…" to "Networks appear here as it finds them"
    !cameraScansNetworks -> "This camera can’t list networks" to "Choose a known network, or Other network."
    !scanAvailable -> "Turn the camera on to find networks" to (if (scanFailed) "The scan did not finish. Try Scan again." else null)
    else -> "No networks found yet" to (if (scanFailed) "The scan did not finish. Try Scan again." else null)
}

/**
 * A station join the camera can carry: 1 to 32 byte name, WPA2 password or an open Wi-Fi. [secured]
 * is the network's security when this phone knows it (its current network, or a setup saved with a
 * password): a secured network needs its password. Unknown or open, an empty password is allowed,
 * and a refused join then asks to check it (`StationRoutes.checkPasswordMessage`). Swift twin:
 * `StationNetworkSetupRules.acceptsPassword`.
 */
public fun validStationCredentials(ssid: String, password: String, hotspot: Boolean, secured: Boolean? = null): Boolean =
    ssid.toByteArray(Charsets.UTF_8).size in 1..32 && password.toByteArray(Charsets.UTF_8).size <= 63 &&
        (password.length >= 8 || (!hotspot && password.isEmpty() && secured != true))

/** The line under the password field: why Connect waits, or what an empty password means. */
public fun stationPasswordNote(password: String, secured: Boolean?): String? = when {
    password.isNotEmpty() -> null
    secured == true -> "This network is secured. Enter its password."
    secured == false -> null
    else -> "Leave it empty only for an open network."
}

/**
 * What this phone knows about [ssid]'s security: a saved setup with a password says it is secured;
 * otherwise [current] (the phone's own network, null when unknown) decides.
 */
public fun stationNetworkSecurity(ssid: String, saved: List<StationNetwork>, current: Boolean?): Boolean? =
    if (saved.any { !it.hotspot && it.ssid == ssid && it.password.isNotEmpty() }) true else current

/**
 * Whether [ssid] is secured, when it is this phone's current Wi-Fi (Android 12 and newer report
 * the security type); null otherwise or when Android withholds the network name.
 */
@Suppress("DEPRECATION")
public fun currentNetworkSecured(context: android.content.Context, ssid: String): Boolean? {
    if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.S) return null
    val info = runCatching { context.applicationContext.getSystemService(android.net.wifi.WifiManager::class.java)?.connectionInfo }
        .getOrNull() ?: return null
    if (info.ssid?.removeSurrounding("\"") != ssid) return null
    return when (info.currentSecurityType) {
        android.net.wifi.WifiInfo.SECURITY_TYPE_OPEN -> false
        android.net.wifi.WifiInfo.SECURITY_TYPE_UNKNOWN -> null
        else -> true
    }
}

/** The band [ssid] uses on this phone, in MHz, when it is the phone's current Wi-Fi; else null. */
@Suppress("DEPRECATION")
private fun currentNetworkFrequency(context: android.content.Context, ssid: String): Int? {
    val info = runCatching { context.applicationContext.getSystemService(android.net.wifi.WifiManager::class.java)?.connectionInfo }
        .getOrNull() ?: return null
    return info.frequency.takeIf { info.ssid?.removeSurrounding("\"") == ssid }
}

/**
 * A warning before cameras are sent to a network this phone uses on 6 GHz: a camera reaches it only
 * on a lower band. iOS does not tell an app its band, so only Android says this.
 */
public fun stationBandNote(frequencyMhz: Int?): String? =
    if (frequencyMhz == null || frequencyMhz < SIX_GHZ_START_MHZ) null
    else "This phone is on this network’s 6 GHz band, which many cameras cannot use. Turn on its 2.4 GHz band too."

private const val SIX_GHZ_START_MHZ = 5_925

/** iOS pins the dark elevated system background so portrait and landscape keep one page. */
private val SETUP_PAGE_BACKGROUND = Color(0xFF1C1C1E)
private val SETUP_ALERT_BACKGROUND = Color(0xFF2A2A2C)

/** Fixed height so paired columns keep their headings and card tops aligned. */
private val SETUP_HEADER_HEIGHT = 24.dp

private fun setupFont(size: Float, weight: FontWeight = FontWeight.Normal): TextStyle = MonitorTypography.text(size, weight)

private fun Modifier.setupClickable(enabled: Boolean, onClick: () -> Unit): Modifier =
    clickable(enabled = enabled, role = Role.Button, onClick = onClick)

/** Matches `monitorCardSurface()`. */
private fun Modifier.setupCard(): Modifier =
    clip(RoundedCornerShape(12.dp)).background(MonitorPalette.surface).border(1.dp, MonitorPalette.border, RoundedCornerShape(12.dp))

private enum class SetupBarAction { Cancel, Back }

/** iOS inline navigation bar: centered title, Cancel or back leading, Done trailing. */
@Composable
private fun SetupNavigationBar(
    title: String,
    leading: SetupBarAction?,
    trailingDone: Boolean,
    enabled: Boolean,
    onLeading: () -> Unit,
    onDone: () -> Unit,
) {
    // Measured from iOS 26: 44 dp glass controls 20 dp under the sheet top.
    Layout(
        content = {
            Text(title, Modifier.semantics { heading() }, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = MonitorPalette.text))
            when (leading) {
                SetupBarAction.Cancel -> SetupBarButton(stringResource(R.string.appkit_cancel), enabled, Modifier, onLeading)
                SetupBarAction.Back -> SetupBarButton(null, enabled, Modifier, onLeading)
                null -> Box(Modifier)
            }
            if (trailingDone) SetupBarButton(stringResource(R.string.appkit_done), enabled, Modifier, onDone) else Box(Modifier)
        },
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 8.dp).height(44.dp),
    ) { measurables, constraints ->
        val loose = constraints.copy(minWidth = 0, minHeight = 0)
        val start = measurables[1].measure(loose)
        val end = measurables[2].measure(loose)
        val gap = 8.dp.roundToPx()
        val width = constraints.maxWidth
        val free = width - start.width - end.width - 2 * gap
        val title = measurables[0].measure(loose.copy(maxWidth = free.coerceAtLeast(0)))
        val lo = start.width + gap
        val hi = width - end.width - gap - title.width
        val x = ((width - title.width) / 2).coerceIn(lo, maxOf(lo, hi))
        val height = constraints.maxHeight
        layout(width, height) {
            start.place(0, (height - start.height) / 2)
            end.place(width - end.width, (height - end.height) / 2)
            title.place(x, (height - title.height) / 2)
        }
    }
}

@Composable
private fun SetupAlertButton(text: String, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.height(44.dp).clip(CircleShape).background(Color.White.copy(alpha = .1f)).setupClickable(true, onClick),
        contentAlignment = Alignment.Center,
    ) { Text(text, style = TextStyle(fontSize = 17.sp, color = MonitorPalette.text)) }
}

@Composable
private fun SetupBarButton(text: String?, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    // iOS 26 glass bar button: a faint fill and rim over the sheet.
    Box(
        modifier.height(44.dp).widthIn(min = 44.dp).alpha(if (enabled) 1f else .4f).clip(CircleShape)
            .background(Color.White.copy(alpha = .03f)).border(1.dp, Color.White.copy(alpha = .1f), CircleShape)
            .setupClickable(enabled, onClick)
            .semantics { if (text == null) contentDescription = "Back" }
            .padding(horizontal = if (text == null) 0.dp else 16.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (text == null) {
            MonitorIcon(MonitorIcon.CHEVRON_LEFT, null, Modifier.size(22.dp), MonitorPalette.text)
        } else {
            Text(text, style = TextStyle(fontSize = 17.sp, color = MonitorPalette.text))
        }
    }
}

/** The app's eyebrow (Settings cards, Cameras groups). */
@Composable
private fun SetupSection(text: String) {
    Text(text, Modifier.semantics { heading() }, color = MonitorPalette.faint,
        style = setupFont(8.5f, FontWeight.Bold).copy(letterSpacing = 1.7.sp))
}

@Composable
private fun SetupSectionHeader(text: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().height(SETUP_HEADER_HEIGHT), verticalAlignment = Alignment.CenterVertically) {
        SetupSection(text)
    }
}

@Composable
private fun SetupHint(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, color = MonitorPalette.muted, style = setupFont(11.5f))
}

@Composable
private fun SetupSpinner(size: Dp) {
    CircularProgressIndicator(Modifier.size(size), color = MonitorPalette.muted, strokeWidth = if (size < 16.dp) 1.5.dp else 2.dp)
}

@Composable
private fun SetupDivider() {
    Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = .06f)))
}

@Composable
private fun SetupGroup(rows: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().setupCard()) { rows() }
}

@Composable
private fun SetupRow(
    icon: MonitorIcon?,
    title: String,
    detail: String?,
    modifier: Modifier = Modifier,
    detailColor: Color? = null,
    lock: Boolean = false,
    progress: Boolean = false,
    chevron: Boolean = true,
) {
    Row(
        modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (progress) SetupSpinner(17.dp)
        else icon?.let { MonitorIcon(it, null, Modifier.size(17.dp), MonitorPalette.accent) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = setupFont(14.5f, FontWeight.Medium), maxLines = 1, overflow = TextOverflow.Ellipsis)
            detail?.let { Text(it, color = detailColor ?: MonitorPalette.muted, style = setupFont(11f)) }
        }
        if (lock) MonitorIcon(MonitorIcon.LOCK, null, Modifier.size(13.dp), MonitorPalette.faint)
        if (chevron) MonitorIcon(MonitorIcon.CHEVRON_RIGHT, null, Modifier.size(16.dp), MonitorPalette.faint)
    }
}

@Composable
private fun SetupCheck(title: String, detail: String?) {
    val good = MonitorLinkHealth.stable
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(20.dp).background(good.copy(alpha = .16f), CircleShape), contentAlignment = Alignment.Center) {
            MonitorIcon(MonitorIcon.CHECK, null, Modifier.size(12.dp), good)
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = setupFont(13f, FontWeight.Medium))
            detail?.let { SetupHint(it) }
        }
    }
}

@Composable
private fun SetupNumbered(number: Int, title: String, detail: String?) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(22.dp).background(MonitorPalette.accent.copy(alpha = .16f), CircleShape), contentAlignment = Alignment.Center) {
            Text("$number", color = MonitorPalette.accent, style = setupFont(11f, FontWeight.Bold))
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = setupFont(13f, FontWeight.Medium))
            detail?.let { SetupHint(it) }
        }
    }
}

/** iOS `InputStyle`: 48 dp raised field, 11 dp corners, 8% white stroke. */
@Composable
private fun SetupInput(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    secure: Boolean = false,
    reveal: Boolean = false,
    capsule: Boolean = false,
    trailing: (@Composable () -> Unit)? = null,
) {
    val shape = if (capsule) CircleShape else RoundedCornerShape(11.dp)
    BasicTextField(
        value = value, onValueChange = onValueChange, enabled = enabled, singleLine = true,
        textStyle = setupFont(15f),
        cursorBrush = SolidColor(MonitorPalette.accent),
        visualTransformation = if (secure && !reveal) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(
            capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
            keyboardType = if (secure) KeyboardType.Password else KeyboardType.Text,
        ),
        modifier = modifier.fillMaxWidth(),
        decorationBox = { inner ->
            Row(
                Modifier.fillMaxWidth().heightIn(min = if (capsule) 44.dp else 48.dp)
                    .background(if (capsule) Color.White.copy(alpha = .08f) else MonitorPalette.tile, shape)
                    .border(1.dp, Color.White.copy(alpha = if (capsule) 0f else .08f), shape)
                    .padding(start = 14.dp, end = if (trailing != null) 2.dp else 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.weight(1f)) {
                    if (value.isEmpty()) Text(placeholder, color = SETUP_PLACEHOLDER, style = setupFont(15f))
                    inner()
                }
                trailing?.invoke()
            }
        },
    )
}

private val SETUP_PLACEHOLDER = Color(0x4DEBEBF5)

@Composable
private fun SetupSecureField(
    label: String,
    value: String,
    reveal: Boolean,
    enabled: Boolean,
    tag: String,
    onReveal: () -> Unit,
    onChange: (String) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        SetupSectionHeader(label)
        SetupInput(
            value, onChange, stringResource(R.string.appkit_password_2), enabled,
            Modifier.testTag(tag).semantics { contentDescription = label.lowercase().replaceFirstChar { it.uppercase() } },
            secure = true, reveal = reveal,
        ) {
            Box(
                Modifier.size(44.dp).setupClickable(enabled, onReveal)
                    .semantics { contentDescription = if (reveal) "Hide password" else "Show password" },
                contentAlignment = Alignment.Center,
            ) {
                MonitorIcon(if (reveal) MonitorIcon.EYE_OFF else MonitorIcon.EYE, null, Modifier.size(18.dp), MonitorPalette.muted)
            }
        }
    }
}
