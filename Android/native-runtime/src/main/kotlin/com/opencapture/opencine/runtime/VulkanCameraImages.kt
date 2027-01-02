package com.opencapture.opencine.runtime

import com.opencapture.openpocketcine.feed.OpcVulkan

/** Image-thread ownership. ImageReader.close also returns all of its acquired images. */
internal class VulkanCameraImages<T : AutoCloseable> {
    private var imported: T? = null
    private var pending: T? = null
    val hasPending get() = pending != null

    fun hold(image: T) {
        pending?.close()
        pending = image
    }

    fun takePending(): T? = pending.also { pending = null }

    fun submitted(image: T, result: Int): Boolean {
        if (result and OpcVulkan.PREVIOUS_RETIRED != 0) {
            imported?.close()
            imported = null
        }
        if (result and OpcVulkan.CAMERA_IMPORTED != 0) imported = image else image.close()
        return result and OpcVulkan.CAMERA_PRESENTED != 0
    }

    fun retire(waitForCompletion: () -> Boolean): Boolean {
        if (imported != null && !waitForCompletion()) return false
        imported?.close()
        imported = null
        takePending()?.close()
        return true
    }
}
