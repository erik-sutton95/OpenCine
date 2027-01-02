package com.opencapture.opencine.insta360.luna

import java.io.File
import kotlin.test.Test
import kotlin.test.assertTrue

/**
 * The host's camera Wi-Fi store unseals with the Keystore and writes preferences: blocking work
 * that must never run on Main. Every backend call into it goes through the shared credential IO
 * helper, as DJI's does (A4-41).
 */
class LunaCredentialIORuleTest {
    @Test
    fun everyCredentialCallRunsThroughTheSharedIOHelper() {
        val source = File("src/main/kotlin/com/opencapture/opencine/insta360/luna/LunaBackend.kt").readLines()
        val calls = source.withIndex().filter { (_, line) ->
            Regex("""\b(savedWifi|saveWifi|forgetWifi)\(""").containsMatchIn(line) &&
                !line.trimStart().startsWith("private val") && !line.trimStart().startsWith("*")
        }
        assertTrue(calls.isNotEmpty(), "LunaBackend no longer reads saved credentials")
        for ((index, line) in calls) {
            // A multi-line transaction also covers the serial stored beside the password.
            val indent = line.takeWhile { it.isWhitespace() }.length
            val enclosing = source.take(index).lastOrNull {
                it.isNotBlank() && it.takeWhile { c -> c.isWhitespace() }.length < indent
            }
            val inTransaction = enclosing?.let { "withCredentialIO(" in it && it.endsWith("{") } == true
            assertTrue(inTransaction || "withCredentialIO(" in line, "LunaBackend.kt:${index + 1} calls the credential store on its caller's thread: ${line.trim()}")
        }
    }
}
