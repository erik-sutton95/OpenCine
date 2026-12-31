package com.opencapture.opencine.appkit

/**
 * Decides when recognized words act: at the first hearing that is exactly a command, and once per
 * utterance. A recognizer rewrites the same audio: interim results grow until a final one closes
 * them. Times are seconds on one monotonic timeline. Swift twin: `VoiceUtteranceGate`.
 *
 * @param settle how long Start and Stop stand unchanged while speech may still go on. It has to
 *   outlast the time between two interim results of the platform's recognizer.
 */
public class VoiceUtteranceGate(private val settle: Double = 0.3) {
    /** [allowed] is false for a command the operator turned off: say so, never send it. */
    public data class Utterance(val command: VoiceCommand, val allowed: Boolean)

    private class Words(val text: String, val end: Double, val heardAt: Double, val speechEnded: Boolean)
    private class Pending(val command: VoiceCommand, val words: List<String>, val end: Double, val due: Double)

    /** The interim words still being rewritten, and the final words they may continue. */
    private var open: String? = null
    private var openEnd = 0.0
    private var closed: Words? = null
    private var pending: Pending? = null
    /** A command heard while another one still ran. */
    private var waiting: Pending? = null
    private var actedThrough = Double.NEGATIVE_INFINITY
    private var actedWords = emptyList<String>()

    /** The words being heard, until they act. */
    public var phrase: String? = null
        private set

    /** When [take] may return a command, while one waits for the rest of the sentence. */
    public val dueAt: Double? get() = pending?.due?.takeIf(Double::isFinite)

    /** @param speechEnded the operator had stopped talking by [end]. */
    public fun hear(
        text: String, start: Double, end: Double, isFinal: Boolean, speechEnded: Boolean, now: Double,
    ) {
        if (!start.isFinite() || !end.isFinite() || !now.isFinite() ||
            start < 0 || end <= start || end > now || now - end > 3
        ) return
        val interim = phrase.takeIf { isFinal && open != null && openEnd >= end }
        var heard = text
        if (start < actedThrough) {
            heard = afterActedWords(heard)
            if (isFinal) {
                actedThrough = end
                actedWords = emptyList()
            }
        }
        if (open == null && closed?.let { continues(it, end, now) } == false) closed = null
        var whole = closed?.let { "${it.text} $heard" } ?: heard
        if (interim != null && keeps(interim, whole)) {
            whole = interim
        } else if (VoiceCommand.words(heard).isEmpty()) {
            if (isFinal) open = null
            return
        }
        open = heard.takeUnless { isFinal }
        openEnd = end
        if (isFinal) closed = Words(whole, end, now, speechEnded)
        phrase = whole.trim()

        val command = VoiceCommand.parse(whole)
        if (command == null) {
            pending = null
            return
        }
        val words = VoiceCommand.words(whole)
        val due = now + wait(command, isFinal, speechEnded)
        val earlier = pending?.takeIf { it.words == words }?.due
        pending = Pending(command, words, end, minOf(due, earlier ?: due))
    }

    /**
     * @param running the command that has no result yet. Another one waits for it; saying the same
     *   one again changes nothing.
     */
    public fun take(now: Double, running: VoiceCommand? = null, allows: (VoiceCommand) -> Boolean): Utterance? {
        pending?.takeIf { now >= it.due }?.let { ready ->
            pending = null
            closed = null
            phrase = null
            actedThrough = ready.end
            actedWords = open?.let(VoiceCommand::words).orEmpty()
            if (ready.command != running) waiting = ready
        }
        val next = waiting.takeIf { running == null } ?: return null
        waiting = null
        if (now - next.end > 3) return null
        return Utterance(next.command, allows(next.command))
    }

    /** Presets change settings and one can be the beginning of another: they wait for the final. */
    private fun wait(command: VoiceCommand, isFinal: Boolean, speechEnded: Boolean): Double = when {
        isFinal && speechEnded -> 0.0
        isFinal -> if (command.changesSettings) 0.45 else 0.15
        command.changesSettings -> Double.POSITIVE_INFINITY
        speechEnded -> 0.15
        else -> settle
    }

    /**
     * A final result can spoil what its interim result heard right a moment earlier in the same
     * audio: it drops the first words, or adds a word for the silence before them.
     */
    private fun keeps(interim: String, final: String): Boolean = VoiceCommand.parse(final) == null &&
        (VoiceCommand.parse(interim) != null || VoiceCommand.isUnfinished(interim))

    /**
     * "Camera" can stand alone for two seconds. Other words only continue when the recognizer split
     * a sentence, and then the next result follows at once.
     */
    private fun continues(words: Words, end: Double, now: Double): Boolean =
        if (VoiceCommand.isUnfinished(words.text)) end - words.end <= 2
        else !words.speechEnded && now - words.heardAt <= 0.45

    /**
     * What follows a command that already acted in the same audio. A rewrite of the command itself
     * leaves nothing, so it can neither repeat nor turn into another command.
     */
    private fun afterActedWords(text: String): String {
        val words = VoiceCommand.words(text)
        if (actedWords.isEmpty() || words.size <= actedWords.size || words.take(actedWords.size) != actedWords) return ""
        val lower = text.lowercase()
        return lower.substring(actedWords.fold(0) { from, word -> lower.indexOf(word, from) + word.length })
    }
}
