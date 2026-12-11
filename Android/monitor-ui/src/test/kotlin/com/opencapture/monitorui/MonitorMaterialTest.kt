package com.opencapture.monitorui

import androidx.compose.ui.graphics.Color
import kotlin.test.Test
import kotlin.test.assertEquals

class MonitorMaterialTest {
    @Test fun missingSampleUsesCanvasExceptScopeKeepsOpaqueTint() {
        assertEquals(Color(0xFF08090A), MonitorMaterial.Compact.fallbackFill())
        assertEquals(Color(0xFF08090A), MonitorMaterial.Record.fallbackFill())
        assertEquals(Color(0xFF08090A), MonitorMaterial.Expanded.fallbackFill())
        assertEquals(1f, MonitorMaterial.Scope.fallbackFill().alpha)
        assertEquals(6f / 255f, MonitorMaterial.Scope.fallbackFill().red, 0.001f)
    }

    @Test fun iosParityLiftsUnsampledPlatesToTheCompositorTone() {
        MonitorIosParity.enabled = true
        try {
            assertEquals(Color(0xFF1F2021), MonitorMaterial.Compact.fallbackFill())
            assertEquals(Color(0xFF1F2021), MonitorMaterial.Record.fallbackFill())
            assertEquals(Color(0xFF1F2021), MonitorMaterial.Expanded.fallbackFill())
            assertEquals(6f / 255f, MonitorMaterial.Scope.fallbackFill().red, 0.001f)
        } finally {
            MonitorIosParity.enabled = false
        }
    }

    /** #469: a faded scope plate fades its opaque fallback too; 100% keeps the fill as it was. */
    @Test fun scopeOpacityFadesTheFallbackFillAndFullOpacityIsUnchanged() {
        assertEquals(MonitorMaterial.Scope.fallbackFill(), MonitorMaterial.Scope.fallbackFill(1f))
        assertEquals(0.35f, MonitorMaterial.Scope.fallbackFill(0.35f).alpha, 0.001f)
        assertEquals(6f / 255f, MonitorMaterial.Scope.fallbackFill(0.35f).red, 0.001f)
        assertEquals(1f, MonitorMaterial.Scope.fallbackFill(2f).alpha)
        assertEquals(0f, MonitorMaterial.Scope.fallbackFill(-1f).alpha)
    }
}
