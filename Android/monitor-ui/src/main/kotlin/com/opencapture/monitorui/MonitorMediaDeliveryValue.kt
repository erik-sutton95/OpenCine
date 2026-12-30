package com.opencapture.monitorui

import androidx.compose.runtime.Immutable

/** Host values and typed actions only; no file, route, credential or delivery owner. */
@Immutable
data class MonitorMediaDeliveryValue(
    val selectionLabel: String,
    val notices: List<Notice> = emptyList(),
    val destinations: List<Destination> = emptyList(),
    /** Services that come later, named together in one line. */
    val upcoming: List<String> = emptyList(),
    val service: Service? = null,
    val export: Export? = null,
    val footer: Footer? = null,
    val status: String? = null,
) {
    enum class Option { BAKE_EXPOSURE, INCLUDE_METADATA, REUPLOAD }
    enum class Selection { LOOK, OUTPUT_CURVE, QUALITY, FORMAT, PROJECT }
    sealed interface Action {
        data object Close : Action
        data object Begin : Action
        data object HopToInternet : Action
        data object RetryProjects : Action
        data object CreateProject : Action
        data class Destination(val id: String) : Action
        data class Option(val option: MonitorMediaDeliveryValue.Option, val on: Boolean) : Action
        data class Selection(val selection: MonitorMediaDeliveryValue.Selection, val id: String) : Action
    }
    @Immutable data class Choice(val id: String, val label: String, val enabled: Boolean = true)
    @Immutable data class Notice(val text: String, val accented: Boolean = false)
    /** [subtitle] says what this destination does, or why it cannot be used now. */
    @Immutable data class Destination(val id: String, val title: String, val subtitle: String, val enabled: Boolean,
        val selected: Boolean = false)
    @Immutable data class Toggle(val title: String, val help: String, val isOn: Boolean, val enabled: Boolean = true)
    @Immutable data class Choices(val title: String, val help: String? = null, val options: List<Choice>, val selectedID: String?)
    /** What is made of the clips: the picture, then how much of it is kept, then the file itself. */
    @Immutable data class Export(
        val look: Choices? = null,
        /** Why a look that is shown cannot be picked for this selection. */
        val lookNotes: List<String> = emptyList(),
        val outputCurve: Choices? = null,
        val bakeExposure: Toggle? = null,
        val quality: Choices? = null,
        /** Said in place of quality choices where every file leaves exactly as recorded. */
        val unchanged: String? = null,
        val details: Details? = null,
    )
    /** The settings most shares never touch, behind one row that says how they stand. */
    @Immutable data class Details(
        val summary: String,
        val filename: String? = null,
        val format: Choices? = null,
        val includeMetadata: Toggle? = null,
        val reupload: Toggle? = null,
    )
    sealed interface Service {
        @Immutable data class InternetGate(val heading: String, val message: String, val busy: Boolean,
            val busyTitle: String = "Switching networks…") : Service
        @Immutable data class Projects(val heading: String, val help: String, val signInNotice: String? = null,
            val loading: Boolean, val error: String? = null, val choices: List<Choice>?, val selectedID: String?,
            val allowsCreation: Boolean = true, val selectedLabel: String? = null) : Service {
            /** A known listed ID wins over the supplied label outside the offered choices. */
            val selectedProjectLabel: String?
                get() = choices?.firstOrNull { it.id == selectedID }?.label ?: selectedLabel
        }
    }
    @Immutable data class Footer(val summary: String? = null, val actionTitle: String, val enabled: Boolean)
}

/** Progress copy and weighting are supplied by the host. */
@Immutable
data class MonitorMediaDeliveryProgressValue(val status: String, val batch: String? = null,
    val fraction: Double, val preparing: Boolean, val showsProgress: Boolean = !preparing)
