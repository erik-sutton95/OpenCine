package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull

/**
 * Issue #465: guide opacity, matte opacity, frame scale, 3:2, the custom ratio, the GUIDES chip
 * badge and the 4x4 grid. Swift mirror: `MonitorGuideStyleTests`.
 */
class MonitorGuideStyleTest {
    @Test
    fun defaultsKeepTodaysBalanceWithAMidStepMatte() {
        val standard = MonitorGuideStyle.STANDARD
        assertEquals(listOf(100, 50, 100), listOf(standard.opacity, standard.maskOpacity, standard.frameScale))
        assertEquals(1.90, standard.customRatio)
        assertEquals(listOf(100, 75, 50, 25), MonitorGuideStyle.OPACITY_STEPS)
        assertEquals(listOf(25, 50, 75, 100), MonitorGuideStyle.MASK_OPACITY_STEPS)
        assertEquals(listOf(100, 95, 90, 85, 80, 75, 70), MonitorGuideStyle.FRAME_SCALE_STEPS)
        assertEquals(0.22f, standard.alpha(0.22f), 1e-6f)
        assertEquals(0.5f, standard.maskAlpha, 1e-6f)
    }

    @Test
    fun valuesSnapToTheirStepsAndScaleTheGuides() {
        var style = MonitorGuideStyle.STANDARD.copy(opacity = 60, maskOpacity = 90, frameScale = 83)
        assertEquals(listOf(50, 100, 85), listOf(style.opacity, style.maskOpacity, style.frameScale))
        assertEquals(0.425f, style.alpha(0.85f), 1e-6f)
        style = style.copy(frameScale = 10)
        assertEquals(70, style.frameScale)
        val frame = style.scaled(MonitorScopeRect(0f, 140f, 1000f, 420f))
        assertEquals(700f, frame.width, 1e-3f)
        assertEquals(294f, frame.height, 1e-3f)
        assertEquals(150f, frame.minX, 1e-3f)
        assertEquals(203f, frame.minY, 1e-3f)
        assertEquals(4.0, MonitorGuideStyle(customRatio = 9.0).customRatio)
        assertEquals(MonitorGuideStyle(opacity = 74), MonitorGuideStyle(opacity = 75))
    }

    @Test
    fun customRatioParsesWidthOverHeightOrADecimalInRange() {
        assertEquals(1.9, MonitorGuideCustomRatio.parse("1.9"))
        assertEquals(2.2, MonitorGuideCustomRatio.parse(" 2.2:1 "))
        assertEquals(1.85, MonitorGuideCustomRatio.parse("37:20"))
        assertEquals(1.37, MonitorGuideCustomRatio.parse("1,37"))
        assertEquals(0.25, MonitorGuideCustomRatio.parse("0.25"))
        assertEquals(4.0, MonitorGuideCustomRatio.parse("4"))
        for (bad in listOf("", "abc", "0.2", "4.5", "1:0", "1:2:3", ":1", "nan", "NaN")) {
            assertNull(MonitorGuideCustomRatio.parse(bad), bad)
        }
        assertEquals("1.90:1", MonitorGuideCustomRatio.label(1.9))
    }

    @Test
    fun threeTwoAndCustomJoinTheFrameLines() {
        assertEquals(
            listOf("2.76:1", "2.39:1", "2.35:1", "2.00:1", "1.85:1", "16:9", "1.66:1", "3:2", "1.43:1", "4:3"),
            MonitorGuideAspect.ratios(MonitorGuideFamily.FILM).map { it.label },
        )
        assertEquals(1.5f, MonitorGuideAspect.THREE_TWO.ratio, 1e-6f)
        assertFalse(MonitorGuideAspect.CUSTOM in MonitorGuideAspect.ratios(MonitorGuideFamily.FILM))
        assertEquals(2.2f, MonitorGuideAspect.CUSTOM.ratio(2.2), 1e-6f)
        assertEquals(1.90f, MonitorGuideAspect.CUSTOM.ratio, 1e-6f)
        assertEquals("2.20:1", MonitorGuideAspect.CUSTOM.label(2.2))
        assertEquals("2.39:1", MonitorGuideAspect.CINEMA.label(2.2))
    }

    @Test
    fun chipBadgeShowsThePrimaryRatioAndHowManyMoreDraw() {
        assertEquals("2.39", MonitorGuideAspect.chipLabel(MonitorGuideAspect.CINEMA, setOf(MonitorGuideAspect.CINEMA), 1.9))
        assertEquals("16:9", MonitorGuideAspect.chipLabel(MonitorGuideAspect.HD, setOf(MonitorGuideAspect.HD), 1.9))
        assertEquals(
            "2.20+2",
            MonitorGuideAspect.chipLabel(
                MonitorGuideAspect.CUSTOM,
                setOf(MonitorGuideAspect.CUSTOM, MonitorGuideAspect.CINEMA, MonitorGuideAspect.WIDE),
                2.2,
            ),
        )
    }

    @Test
    fun thePrimaryIsTheLastChosenRatioOrTheWidestStillDrawn() {
        val both = setOf(MonitorGuideAspect.HD, MonitorGuideAspect.WIDE)
        assertEquals(MonitorGuideAspect.HD, MonitorGuideAspect.primary(MonitorGuideAspect.HD, both, 1.9))
        assertEquals(MonitorGuideAspect.WIDE, MonitorGuideAspect.primary(MonitorGuideAspect.CINEMA, both, 1.9))
        assertEquals(MonitorGuideAspect.CINEMA, MonitorGuideAspect.primary(MonitorGuideAspect.CINEMA, emptySet(), 1.9))
    }

    @Test
    fun fourByFourIsItsOwnRowAtQuarterLines() {
        assertEquals(listOf("Thirds", "Phi Grid", "Diagonal"), MonitorGridGeometry.optionLabels)
        assertEquals("4x4", MonitorGridGeometry.FOUR_BY_FOUR_LABEL)
        assertEquals(listOf(0.25f, 0.5f, 0.75f), MonitorGridGeometry.fourByFourFractions)
        val lines = MonitorGridGeometry.segments(
            MonitorScopeRect(0f, 0f, 100f, 100f), thirds = false, phi = false, diagonal = false, fourByFour = true,
        )
        assertEquals(6, lines.size)
        assertEquals(listOf(25f, 50f, 75f), lines.filter { it.from.x == it.to.x }.map { it.from.x })
    }
}
