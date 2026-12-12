package com.opencapture.monitorui.settings

import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.R
import com.opencapture.monitorui.language.AppLanguageChoice
import com.opencapture.monitorui.language.AppLanguageOption

/**
 * The Language card (S13-001): System Default first, then the languages the app ships, each named
 * in its own language. The host owns the choice and says, in [help], when a change applies
 * (SwiftUI twin: `MonitorLanguageSettings`).
 */
@Composable
public fun MonitorLanguageSettings(
    options: List<AppLanguageOption>,
    selection: AppLanguageChoice,
    help: String? = null,
    feedback: () -> Unit = {},
    onSelect: (AppLanguageChoice) -> Unit,
) {
    // The row picked here, shown until the host's next selection arrives.
    var picked by remember(selection) { mutableStateOf<AppLanguageChoice?>(null) }
    MonitorSettingsRowCard(stringResource(R.string.monitor_settings_language)) {
        Column(Modifier.selectableGroup()) {
            options.forEachIndexed { index, option ->
                val selected = option.choice == (picked ?: selection)
                val access = Modifier.selectable(
                    selected = selected,
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    role = Role.RadioButton,
                    onClick = { if (!selected) { feedback(); picked = option.choice; onSelect(option.choice) } },
                ).testTag("monitor.settings.language.${option.id}")
                SettingsInlineRowLayout(languageTitle(option), null, index > 0, false, access) {
                    MonitorIcon(MonitorIcon.CHECK, null, Modifier.size(13.dp).alpha(if (selected) 1f else 0f),
                        MonitorPalette.accent)
                }
            }
        }
        if (!help.isNullOrEmpty()) {
            Text(help, Modifier.fillMaxWidth().padding(vertical = 8.dp),
                style = MonitorTypography.text(10f, FontWeight.Normal), color = MonitorPalette.muted)
        }
    }
}

/** System Default in the interface language; a language in its own. */
@Composable
private fun languageTitle(option: AppLanguageOption): String =
    option.language?.endonym ?: stringResource(R.string.monitor_settings_language_system)
