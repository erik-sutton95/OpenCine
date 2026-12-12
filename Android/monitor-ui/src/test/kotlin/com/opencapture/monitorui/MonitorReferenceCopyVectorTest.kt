package com.opencapture.monitorui

import java.io.File
import java.lang.reflect.Modifier
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/reference-copy.tsv`. Swift owns the same copy in
 * `Sources/MonitorPresentation/MonitorReferenceCopy.swift` and reads the same rows
 * (`MonitorReferenceCopyVectorTests`), so the Reference tool reads the same on both platforms.
 */
class MonitorReferenceCopyVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "reference-copy.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun rows(kind: String) = rows.filter { it[0] == kind }

    private val constants: Map<String, String> =
        MonitorReferenceCopy::class.java.declaredFields
            .filter { Modifier.isStatic(it.modifiers) && it.type == String::class.java }
            .associate { it.name to it.get(null) as String }

    /** The fixture key is the Swift name; Kotlin spells it in UPPER_SNAKE_CASE. */
    private fun kotlinName(key: String) = key.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()

    @Test
    fun `every constant reads the shared text`() {
        val fixture = rows("text")
        assertEquals(constants.keys, fixture.map { kotlinName(it[1]) }.toSet(), "fixture missing or a constant unshared")
        assertEquals(constants.size, fixture.size, "a key appears twice")
        for (row in fixture) assertEquals(row[2], constants[kotlinName(row[1])], row.toString())
    }

    @Test
    fun `derived labels read the shared text`() {
        val divider = rows("divider")
        assertTrue(divider.isNotEmpty())
        for (row in divider) {
            val fraction = if (row[1] == "nan") Double.NaN else row[1].toDouble()
            assertEquals(row[2], MonitorReferenceCopy.dividerValue(fraction), row.toString())
        }
        val interval = rows("interval")
        assertTrue(interval.isNotEmpty())
        for (row in interval) {
            val seconds = if (row[1] == "nan") Double.NaN else row[1].toDouble()
            assertEquals(row[2], MonitorReferenceCopy.intervalValue(seconds), row.toString())
        }
        val state = rows("state")
        assertEquals(3, state.size)
        for (row in state) assertEquals(row[3], MonitorReferenceCopy.state(row[1] == "1", row[2] == "1"), row.toString())
    }
}
