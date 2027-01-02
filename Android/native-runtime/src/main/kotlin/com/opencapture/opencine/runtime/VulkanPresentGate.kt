package com.opencapture.opencine.runtime

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Serializes live Vulkan present against window detach and native destroy.
 *
 * `vkQueuePresentKHR` must not run after `surfaceDestroyed` returns - Android
 * then destroys the `ANativeWindow` mutex. `vkCreateImage` /
 * `DestroySwapchainKHR` must not run after `nativeDestroy`.
 */
class VulkanPresentGate {
    private val lock = ReentrantLock()
    private val idle = lock.newCondition()
    private var attached = false
    private var released = false
    private var inFlight = 0
    private var generation = 0L
    private var detaching = false

    val windowReady: Boolean
        get() = lock.withLock { attached && !released }

    val isReleased: Boolean
        get() = lock.withLock { released }

    internal fun requestWindow(replacing: Long? = null): Long? = lock.withLock {
        if (released || detaching || (replacing != null && replacing != generation)) return null
        attached = false
        ++generation
    }

    internal fun current(ticket: Long): Boolean = lock.withLock {
        !released && !detaching && generation == ticket
    }

    /** The image thread serializes attach, resize and present. Destruction may enter
     * during a native call. It invalidates the ticket first and drains that call. */
    internal fun attach(ticket: Long, nativeAttach: () -> Boolean): Boolean? {
        lock.withLock {
            if (!current(ticket)) return null
            inFlight++
        }
        try {
            val ok = nativeAttach()
            return lock.withLock {
                if (!current(ticket)) return null
                attached = ok
                ok
            }
        } finally {
            endSubmit()
        }
    }

    fun attach() {
        lock.withLock {
            if (released || detaching) return
            attached = true
        }
    }

    /** Stop new presents and wait for in-flight submit. Then drop the native window. */
    fun detach() = detachWindow {}

    internal fun detachWindow(invalidate: () -> Unit = {}, nativeDetach: () -> Unit) {
        lock.withLock {
            if (released) return
            detaching = true
            generation++
            attached = false
            try {
                invalidate()
                waitIdleLocked()
                if (!released) nativeDetach()
            } finally {
                detaching = false
            }
        }
    }

    /** Stop new presents, wait for in-flight submit, then `nativeDestroy` is safe. */
    fun release() {
        lock.withLock {
            attached = false
            generation++
            released = true
            waitIdleLocked()
        }
    }

    fun beginSubmit(): Boolean = beginWindowSubmit() != null

    internal fun beginWindowSubmit(): Long? = lock.withLock {
        if (!attached || released) return null
        inFlight += 1
        generation
    }

    fun endSubmit() {
        lock.withLock {
            if (inFlight > 0) inFlight -= 1
            if (inFlight == 0) idle.signalAll()
        }
    }

    fun shouldFallbackOnSubmitFailure(): Boolean = windowReady

    private fun waitIdleLocked() {
        while (inFlight > 0) {
            idle.awaitUninterruptibly()
        }
    }
}
