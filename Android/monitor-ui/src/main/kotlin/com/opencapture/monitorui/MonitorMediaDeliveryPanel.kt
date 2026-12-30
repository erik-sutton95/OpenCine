package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.settings.MonitorSettingsChoices
import com.opencapture.monitorui.settings.MonitorSettingsHelpBadge

private val DeliveryOptionShape = RoundedCornerShape(12.dp)

/**
 * One page in the order an operator decides: where it goes, how it looks, how much of it is kept,
 * and last the file itself. The host supplies only each destination's artwork.
 */
@Composable
fun MonitorMediaDeliveryPanel(
    value: MonitorMediaDeliveryValue,
    onAction: (MonitorMediaDeliveryValue.Action) -> Unit,
    modifier: Modifier = Modifier,
    destinationIcon: @Composable (String) -> Unit,
) {
    var detailsOpen by rememberSaveable { mutableStateOf(false) }
    BoxWithConstraints(modifier) {
        // A phone on its side: the clip's settings beside where it goes, not below it.
        val wide = maxHeight < 420.dp && maxWidth >= 600.dp
        Column(Modifier.widthIn(max = if (wide) 760.dp else 620.dp).fillMaxWidth().heightIn(max = 520.dp)
            .clip(RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp))
            .monitorMaterial(MonitorMaterial.Delivery)
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
            .padding(16.dp)) {
            DeliveryHeader(value, onAction)
            Spacer(Modifier.height(12.dp))
            val export = value.export
            if (wide) Row(Modifier.weight(1f, fill = false), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                Column(Modifier.weight(1f)) {
                    DeliverySections("monitor.share.destinationScroll", Modifier.weight(1f, fill = false)) {
                        DeliveryDestinationSections(value, onAction, destinationIcon)
                        DeliveryUpcoming(value.upcoming)
                    }
                    DeliveryFooter(value.footer, onAction)
                }
                if (export != null) DeliverySections("monitor.share.optionsScroll", Modifier.weight(1f)) {
                    DeliveryExport(export, detailsOpen, { detailsOpen = !detailsOpen }, onAction)
                }
            } else {
                DeliverySections("monitor.share.optionsScroll", Modifier.weight(1f, fill = false)) {
                    DeliveryDestinationSections(value, onAction, destinationIcon)
                    if (export != null) DeliveryExport(export, detailsOpen, { detailsOpen = !detailsOpen }, onAction)
                    DeliveryUpcoming(value.upcoming)
                }
                DeliveryFooter(value.footer, onAction)
            }
        }
    }
}

@Composable private fun DeliverySections(tag: String, modifier: Modifier, content: @Composable () -> Unit) {
    val scroll = rememberScrollState()
    Column(modifier.monitorScrollFade(scroll).verticalScroll(scroll).testTag(tag),
        verticalArrangement = Arrangement.spacedBy(18.dp)) { content() }
}

@Composable private fun DeliveryDestinationSections(value: MonitorMediaDeliveryValue,
    action: (MonitorMediaDeliveryValue.Action) -> Unit, icon: @Composable (String) -> Unit) {
    value.notices.forEach { DeliveryNote(it.text, accented = it.accented) }
    // A service section right below says more than its destination's own line.
    if (value.destinations.isNotEmpty()) DeliveryDestinations(value.destinations, describesSelected = value.service == null, action, icon)
    value.service?.let { DeliveryService(it, action) }
    value.status?.let { Text(it, style = MonitorTypography.text(12f), color = MonitorPalette.accent) }
}

@Composable private fun DeliveryUpcoming(titles: List<String>) {
    if (titles.isNotEmpty()) Text(stringResource(R.string.monitor_coming_later_x, titles.joinToString(", ")),
        style = MonitorTypography.text(10f), color = MonitorPalette.faint, modifier = Modifier.testTag("monitor.share.upcoming"))
}

@Composable private fun DeliveryFooter(footer: MonitorMediaDeliveryValue.Footer?, action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    if (footer == null) return
    Spacer(Modifier.height(12.dp))
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        footer.summary?.let { Text(it, style = MonitorTypography.readout(9.5f), color = MonitorPalette.muted,
            modifier = Modifier.testTag("monitor.share.summary")) }
        DeliveryActionButton(footer.actionTitle, footer.enabled, Modifier.testTag("monitor.share.begin")) {
            action(MonitorMediaDeliveryValue.Action.Begin)
        }
    }
}

@Composable private fun DeliveryDestinations(destinations: List<MonitorMediaDeliveryValue.Destination>, describesSelected: Boolean,
    action: (MonitorMediaDeliveryValue.Action) -> Unit, icon: @Composable (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        DeliverySectionHeader(stringResource(R.string.monitor_send_to))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            destinations.forEach { destination ->
                Column(Modifier.weight(1f).deliveryOptionPlate(selected = destination.selected)
                    .monitorChromeClickable(enabled = destination.enabled) {
                        action(MonitorMediaDeliveryValue.Action.Destination(destination.id))
                    }.semantics { selected = destination.selected }
                    .testTag("monitor.share.destination.${destination.id}")
                    .padding(horizontal = 6.dp, vertical = 11.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Box(Modifier.size(20.dp), contentAlignment = Alignment.Center) { icon(destination.id) }
                    Text(destination.title, style = MonitorTypography.text(12f, FontWeight.SemiBold), maxLines = 1,
                        overflow = TextOverflow.Ellipsis, color = if (destination.enabled) MonitorPalette.text else MonitorPalette.faint)
                }
            }
        }
        if (describesSelected) destinations.filter { it.selected && it.enabled }.forEach { DeliveryNote(it.subtitle) }
        destinations.filter { !it.enabled }.forEach { DeliveryNote("${it.title}: ${it.subtitle}") }
    }
}

@Composable private fun DeliveryHeader(value: MonitorMediaDeliveryValue, action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        MonitorIcon(MonitorIcon.SHARE, null, Modifier.size(13.dp), MonitorPalette.text)
        Text(stringResource(R.string.monitor_share), style = MonitorTypography.text(12.5f, FontWeight.Bold), color = MonitorPalette.text)
        Text(value.selectionLabel, Modifier.weight(1f), style = MonitorTypography.text(12f), color = MonitorPalette.muted, maxLines = 1)
        Box(Modifier.size(30.dp).clip(CircleShape).monitorMaterial(MonitorMaterial.Delivery, CircleShape)
            .monitorChromeClickable { action(MonitorMediaDeliveryValue.Action.Close) }
            .semantics { contentDescription = "Close" }.testTag("monitor.share.close"), contentAlignment = Alignment.Center) {
            MonitorIcon(MonitorIcon.X, null, Modifier.size(11.4.dp), MonitorPalette.text)
        }
    }
}

@Composable private fun DeliveryService(service: MonitorMediaDeliveryValue.Service, action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        when (service) {
            is MonitorMediaDeliveryValue.Service.InternetGate -> {
                DeliverySectionHeader(service.heading)
                Text(service.message, style = MonitorTypography.text(13f), color = MonitorPalette.muted)
                if (service.busy) DeliveryBusy(service.busyTitle)
                else DeliveryActionButton(stringResource(R.string.monitor_hop_to_internet), true) { action(MonitorMediaDeliveryValue.Action.HopToInternet) }
            }
            is MonitorMediaDeliveryValue.Service.Projects -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    DeliverySectionHeader(service.heading)
                    MonitorSettingsHelpBadge(service.help)
                }
                service.signInNotice?.let { Text(it, style = MonitorTypography.text(12f), color = MonitorPalette.muted) }
                when {
                    service.loading -> DeliveryBusy(stringResource(R.string.monitor_loading_projects))
                    service.error != null -> {
                        Text(service.error, style = MonitorTypography.text(12f), color = MonitorPalette.accent)
                        Text(stringResource(R.string.monitor_retry), style = MonitorTypography.text(13f, FontWeight.SemiBold), color = MonitorPalette.accent,
                            modifier = Modifier.monitorChromeClickable { action(MonitorMediaDeliveryValue.Action.RetryProjects) })
                    }
                    service.choices != null -> {
                        var expanded by remember { mutableStateOf(false) }
                        Box {
                            Row(Modifier.fillMaxWidth().deliveryOptionPlate().monitorChromeClickable { expanded = true }
                                .padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                MonitorIcon(MonitorIcon.FOLDER, null, Modifier.size(14.dp), MonitorPalette.muted)
                                Text(service.selectedProjectLabel ?: stringResource(R.string.monitor_select_a_project),
                                    Modifier.weight(1f), style = MonitorTypography.text(13f, FontWeight.SemiBold), color = MonitorPalette.text)
                                MonitorIcon(MonitorIcon.CHEVRONS_UP_DOWN, null, Modifier.size(11.dp), MonitorPalette.muted)
                            }
                            DropdownMenu(expanded, onDismissRequest = { expanded = false }) {
                                if (service.choices.isEmpty()) DropdownMenuItem(text = { Text(stringResource(R.string.monitor_no_projects)) }, onClick = {}, enabled = false)
                                service.choices.forEach { choice ->
                                    DropdownMenuItem(text = { Text(choice.label) }, onClick = {
                                        expanded = false; action(MonitorMediaDeliveryValue.Action.Selection(MonitorMediaDeliveryValue.Selection.PROJECT, choice.id))
                                    })
                                }
                            }
                        }
                        if (service.allowsCreation) Text(stringResource(R.string.monitor_create_new_project), style = MonitorTypography.text(13f, FontWeight.SemiBold), color = MonitorPalette.text,
                            modifier = Modifier.fillMaxWidth().deliveryOptionPlate().monitorChromeClickable {
                                action(MonitorMediaDeliveryValue.Action.CreateProject)
                            }.padding(12.dp))
                    }
                }
            }
        }
    }
}

@Composable private fun DeliveryExport(export: MonitorMediaDeliveryValue.Export, detailsOpen: Boolean, toggleDetails: () -> Unit,
    action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    export.look?.let { look ->
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            DeliverySectionHeader(stringResource(R.string.monitor_share_look))
            DeliveryChoices(look, MonitorMediaDeliveryValue.Selection.LOOK, action)
            export.lookNotes.forEach { DeliveryNote(it) }
            export.outputCurve?.let { DeliveryChoices(it, MonitorMediaDeliveryValue.Selection.OUTPUT_CURVE, action) }
            export.bakeExposure?.let { DeliveryToggle(it, MonitorMediaDeliveryValue.Option.BAKE_EXPOSURE, action) }
        }
    }
    if (export.quality != null || export.unchanged != null) Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        DeliverySectionHeader(stringResource(R.string.monitor_share_quality))
        export.quality?.let { DeliveryChoices(it, MonitorMediaDeliveryValue.Selection.QUALITY, action) }
        export.unchanged?.let { DeliveryNote(it, modifier = Modifier.testTag("monitor.share.unchanged")) }
    }
    export.details?.let { DeliveryDetails(it, detailsOpen, toggleDetails, action) }
}
@Composable private fun DeliveryDetails(details: MonitorMediaDeliveryValue.Details, open: Boolean, toggle: () -> Unit,
    action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    val standing = stringResource(if (open) R.string.monitor_expanded else R.string.monitor_collapsed)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().deliveryOptionPlate().monitorChromeClickable(onClick = toggle)
            .semantics { stateDescription = standing }.testTag("monitor.share.details")
            .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(R.string.monitor_file_details), style = MonitorTypography.text(12.5f, FontWeight.SemiBold), color = MonitorPalette.text)
                Text(details.summary, style = MonitorTypography.text(10.5f), color = MonitorPalette.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            MonitorIcon(if (open) MonitorIcon.CHEVRON_UP else MonitorIcon.CHEVRON_DOWN, null, Modifier.size(12.dp), MonitorPalette.muted)
        }
        if (open) {
            details.filename?.let { filename ->
                Column(Modifier.fillMaxWidth().deliveryOptionPlate().padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(stringResource(R.string.monitor_filename), style = MonitorTypography.text(12f, FontWeight.SemiBold), color = MonitorPalette.muted)
                    Text(filename, style = MonitorTypography.readout(13f), color = MonitorPalette.text)
                }
            }
            details.format?.let { DeliveryChoices(it, MonitorMediaDeliveryValue.Selection.FORMAT, action) }
            details.includeMetadata?.let { DeliveryToggle(it, MonitorMediaDeliveryValue.Option.INCLUDE_METADATA, action) }
            details.reupload?.let { DeliveryToggle(it, MonitorMediaDeliveryValue.Option.REUPLOAD, action) }
        }
    }
}
@Composable private fun DeliveryNote(text: String, modifier: Modifier = Modifier, accented: Boolean = false) {
    Text(text, modifier, style = MonitorTypography.text(11f), color = if (accented) MonitorPalette.accent else MonitorPalette.muted)
}
@Composable private fun DeliveryToggle(toggle: MonitorMediaDeliveryValue.Toggle, option: MonitorMediaDeliveryValue.Option,
    action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    Row(Modifier.fillMaxWidth().deliveryOptionPlate().padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.weight(1f)) {
            Text(toggle.title, style = MonitorTypography.text(12.5f, FontWeight.SemiBold),
                color = if (toggle.enabled) MonitorPalette.text else MonitorPalette.faint)
            Text(toggle.help, style = MonitorTypography.text(10.5f), color = MonitorPalette.muted)
        }
        Switch(toggle.isOn, { action(MonitorMediaDeliveryValue.Action.Option(option, it)) }, enabled = toggle.enabled,
            modifier = Modifier.semantics { contentDescription = toggle.title },
            colors = SwitchDefaults.colors(checkedTrackColor = MonitorPalette.accent))
    }
}
@Composable private fun DeliveryChoices(choices: MonitorMediaDeliveryValue.Choices, selection: MonitorMediaDeliveryValue.Selection,
    action: (MonitorMediaDeliveryValue.Action) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (choices.title.isNotEmpty()) Text(choices.title, style = MonitorTypography.text(12.5f, FontWeight.SemiBold), color = MonitorPalette.text)
        MonitorSettingsChoices<String?>(options = choices.options.map { it.id }, selected = choices.selectedID, accentSelection = true,
            enabled = { id -> choices.options.firstOrNull { it.id == id }?.enabled ?: true },
            title = { id -> choices.options.firstOrNull { it.id == id }?.label ?: "" },
            onSelect = { id -> if (id != null) action(MonitorMediaDeliveryValue.Action.Selection(selection, id)) })
        choices.help?.let { DeliveryNote(it) }
    }
}
@Composable private fun DeliverySectionHeader(title: String) {
    Text(title, style = MonitorTypography.readout(10f, FontWeight.Bold), color = MonitorPalette.muted)
}
@Composable private fun DeliveryBusy(title: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(16.dp), color = MonitorPalette.accent, strokeWidth = 2.dp)
        Text(title, style = MonitorTypography.text(12f), color = MonitorPalette.muted)
    }
}
@Composable private fun DeliveryActionButton(title: String, enabled: Boolean, modifier: Modifier = Modifier, action: () -> Unit) {
    Box(modifier.fillMaxWidth().clip(DeliveryOptionShape)
        .background(if (enabled) MonitorPalette.accent.copy(alpha = .22f) else MonitorPalette.border.copy(alpha = .25f))
        .border(1.dp, if (enabled) MonitorPalette.accent.copy(alpha = .55f) else MonitorPalette.border, DeliveryOptionShape)
        .monitorChromeClickable(enabled = enabled, onClick = action).padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
        Text(title, style = MonitorTypography.text(12.5f, FontWeight.SemiBold), color = if (enabled) MonitorPalette.text else MonitorPalette.faint)
    }
}
private fun Modifier.deliveryOptionPlate(selected: Boolean = false): Modifier = clip(DeliveryOptionShape)
    .background(if (selected) MonitorPalette.accent.copy(alpha = .18f) else Color.White.copy(alpha = .04f), DeliveryOptionShape)
    .then(if (selected) Modifier.border(1.dp, MonitorPalette.accent.copy(alpha = .6f), DeliveryOptionShape) else Modifier)

/** Existing four-parameter/trailing-lambda contract retains its compact default rendering. */
@Composable
fun MonitorMediaDeliveryProgress(
    value: MonitorMediaDeliveryProgressValue,
    onCancel: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    destinationIcon: @Composable () -> Unit,
) {
    MonitorMediaDeliveryProgress(value, onCancel, modifier, onExpand = null, destinationIcon = destinationIcon)
}

/** An optional independent expansion action leaves cancellation owned by the same host. */
@Composable
fun MonitorMediaDeliveryProgress(
    value: MonitorMediaDeliveryProgressValue,
    onCancel: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    onExpand: (() -> Unit)? = null,
    destinationIcon: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(50)
    Box(modifier.fillMaxWidth().shadow(12.dp, shape, ambientColor = Color.Black.copy(alpha = .35f))
        .clip(shape).monitorMaterial(MonitorMaterial.Delivery, shape).padding(horizontal = 14.dp, vertical = 11.dp)) {
        MonitorMediaDeliveryProgressContent(value, onCancel, onExpand, destinationIcon = destinationIcon)
    }
}
