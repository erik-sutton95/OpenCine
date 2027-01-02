package com.opencapture.opencine.runtime

import com.opencapture.openpocketcine.feed.OpcVulkan
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class VulkanCameraImagesTest {
    private class Frame : AutoCloseable {
        var closed = false
        override fun close() {
            check(!closed)
            closed = true
        }
    }

    @Test fun timeoutAndDetachedFramesDoNotReturnAnImportedImageToTheDecoder() {
        val images = VulkanCameraImages<Frame>()
        val first = Frame()
        val imported = OpcVulkan.PREVIOUS_RETIRED or OpcVulkan.CAMERA_IMPORTED
        assertTrue(images.submitted(first, imported or OpcVulkan.CAMERA_PRESENTED))
        val rejected = Frame()
        assertFalse(images.submitted(rejected, 0))
        assertTrue(rejected.closed)
        val pending = Frame()
        images.hold(pending)
        images.hold(Frame())
        assertTrue(pending.closed)
        assertFalse(first.closed)
        val failedPresent = checkNotNull(images.takePending())
        assertFalse(images.submitted(failedPresent, imported))
        assertTrue(first.closed)
        assertFalse(images.retire { false })
        assertFalse(failedPresent.closed)
        assertTrue(images.retire { true })
        assertTrue(failedPresent.closed)
    }
}
