package com.opencapture.monitorui.settings

import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.R
import com.opencapture.opencine.media.MediaCacheLimit

/** What the Cache Limit row explains, the same on every app (Swift `MonitorCacheSettings.limitHelp`). */
public const val MONITOR_CACHE_LIMIT_HELP: String =
    "When the cache reaches this size, the clips used longest ago are removed from this phone. Clips playing, exporting or downloading are kept, and the camera card is never touched."

/** The host supplies cache scope, current IO state and actions. A null [cacheLimit] leaves the Cache Limit row out. */
@Composable
public fun MonitorCacheSettings(
    cacheOriginals: Boolean? = null, sizeLabel: String, clearing: Boolean = false,
    cacheHelp: String = "", scopeHelp: String, clearHelp: String,
    onCacheOriginals: ((Boolean) -> Unit)? = null, clear: () -> Unit, feedback: () -> Unit = {},
    cacheLimit: MediaCacheLimit? = null, onCacheLimit: ((MediaCacheLimit) -> Unit)? = null,
    limitHelp: String = MONITOR_CACHE_LIMIT_HELP,
) {
    MonitorSettingsRowCard {
        if (cacheOriginals != null && onCacheOriginals != null) {
            MonitorSettingsSwitchInlineRow(
                title = stringResource(R.string.monitor_full_resolution_caching), help = cacheHelp,
                showTopDivider = false, isOn = cacheOriginals,
            ) { feedback(); onCacheOriginals(!cacheOriginals) }
        }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_local_media_cache), scopeHelp,
            showTopDivider = cacheOriginals != null && onCacheOriginals != null) {
            MonitorSettingsValueText(sizeLabel)
        }
        if (cacheLimit != null && onCacheLimit != null) {
            MonitorSettingsInlineRow(stringResource(R.string.monitor_cache_limit), limitHelp, stacked = true) {
                MonitorSettingsChoices(MediaCacheLimit.choices, cacheLimit, testTag = "monitor.cache.limit",
                    title = { it.label }) { choice ->
                    if (choice != cacheLimit) { feedback(); onCacheLimit(choice) }
                }
            }
        }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_clear_cache), clearHelp) {
            if (clearing) MonitorSettingsValueText(stringResource(R.string.monitor_clearing))
            else MonitorSettingsTextAction(stringResource(R.string.monitor_clear), color = MonitorPalette.recording, onClick = clear)
        }
    }
}

/** App identity and protocol descriptions are supplied as content. */
@Composable
public fun MonitorAppInformationSettings(
    theme: String, protocolName: String, version: String,
    themeHelp: String, protocolHelp: String, versionHelp: String,
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_app_information)) {
        MonitorSettingsInlineRow(stringResource(R.string.monitor_theme), themeHelp, showTopDivider = false) { MonitorSettingsValueText(theme) }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_protocol_implementation), protocolHelp) { MonitorSettingsValueText(protocolName) }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_app_version), versionHelp) { MonitorSettingsValueText(version) }
    }
}

/** App-owned document and external navigation actions. */
@Composable
public fun MonitorProjectLegalSettings(
    sourceHelp: String, termsHelp: String,
    source: () -> Unit, privacy: () -> Unit, terms: () -> Unit,
    licenses: (() -> Unit)? = null, notice: (() -> Unit)? = null,
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_project_legal)) {
        MonitorSettingsInlineRow(stringResource(R.string.monitor_source_code), sourceHelp, showTopDivider = false) {
            val openSourceCodeLabel = stringResource(R.string.monitor_open_source_code)
            MonitorSettingsActionPill(stringResource(R.string.monitor_open), onClick = source,
                modifier = Modifier.semantics { contentDescription = openSourceCodeLabel })
        }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_privacy), stringResource(R.string.monitor_what_this_app_stores_on_this)) {
            val openPrivacyPolicyLabel = stringResource(R.string.monitor_open_privacy_policy)
            MonitorSettingsActionPill(stringResource(R.string.monitor_open), onClick = privacy,
                modifier = Modifier.semantics { contentDescription = openPrivacyPolicyLabel })
        }
        MonitorSettingsInlineRow(stringResource(R.string.monitor_terms), termsHelp) {
            val openTermsOfUseLabel = stringResource(R.string.monitor_open_terms_of_use)
            MonitorSettingsActionPill(stringResource(R.string.monitor_open), onClick = terms,
                modifier = Modifier.semantics { contentDescription = openTermsOfUseLabel })
        }
        licenses?.let { action ->
            MonitorSettingsInlineRow(stringResource(R.string.monitor_licenses), stringResource(R.string.monitor_apache_2_0_and_third_party)) {
                val openLicensesLabel = stringResource(R.string.monitor_open_licenses)
                MonitorSettingsActionPill(stringResource(R.string.monitor_open), onClick = action,
                    modifier = Modifier.semantics { contentDescription = openLicensesLabel })
            }
        }
        notice?.let { action ->
            MonitorSettingsInlineRow(stringResource(R.string.monitor_notice), stringResource(R.string.monitor_attribution_shipped_with_the_app)) {
                val openNoticeLabel = stringResource(R.string.monitor_open_notice)
                MonitorSettingsActionPill(stringResource(R.string.monitor_open), onClick = action,
                    modifier = Modifier.semantics { contentDescription = openNoticeLabel })
            }
        }
    }
}
