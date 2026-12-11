package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MonitorLayoutPolicyTest {
    @Test
    fun portraitRevisionRestoresTopPlacementAndKeepsFocusOnTheLeft() {
        for ((width, height, top) in listOf(Triple(320f, 568f, 24f), Triple(393f, 852f, 59f), Triple(440f, 956f, 62f), Triple(744f, 1133f, 24f))) {
            val layout = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = top, safeBottom = 34f)
            assertEquals(maxOf(0f, (if (layout.tablet) top else maxOf(44f, top)) - if (layout.tablet) 0f else 6f), layout.status.y)
            assertTrue(layout.focusReset.maxX < width / 2f)
            assertTrue(layout.focusReset.maxY + 8f <= layout.assists.y)
            if (!layout.tablet) assertEquals(maxOf(4f, maxOf(44f, top) - 40f) + 7f, layout.telemetry.y)
        }
    }

    @Test
    fun immersivePortraitInsetsReserveSeparateHeaderRows() {
        for (top in listOf(0f, 24f, 30.333333f, 44f, 59f, 62f)) {
            val layout = MonitorLayoutPolicy.fieldMonitor(360f, 800f, safeTop = top)
            assertTrue(layout.status.y >= 38f)
            assertTrue(layout.telemetry.maxY + 2f <= layout.status.y)
            assertEquals(top, MonitorLayoutPolicy.portraitHeaderSafeTop(800f, 360f, top))
            assertEquals(top, MonitorLayoutPolicy.portraitHeaderSafeTop(744f, 1133f, top))
        }
    }

    @Test
    fun portraitAeUnlockClearsFitFillRecenterAndJoystick() {
        fun overlaps(a: MonitorRect, b: MonitorRect) = a.x < b.maxX && b.x < a.maxX && a.y < b.maxY && b.y < a.maxY
        for ((width, height) in listOf(360f to 800f, 393f to 852f, 412f to 915f)) {
            for (joystick in MonitorJoystickSize.entries) {
                val layout = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 44f, safeBottom = 34f, joystick = joystick)
                val unlock = MonitorLayoutPolicy.aeUnlock(layout.focusReset, layout.assists.maxX, layout.picture.midX, true)
                for (other in listOf(layout.aspectToggle, layout.focusReset, layout.stick, layout.zoom, layout.gimbal, layout.assists)) {
                    assertTrue(!overlaps(unlock, other), "$width $joystick $other")
                }
                assertTrue(unlock.maxX < width / 2f && unlock.maxY <= layout.values.y)
            }
        }
    }

    @Test
    fun phoneAndTabletPortraitValuesStayAboveSystemActions() {
        val devices = listOf(320f to 568f, 375f to 667f, 393f to 852f, 430f to 932f, 744f to 1133f, 1024f to 1366f)
        for ((width, height) in devices) for (aspect in listOf(16f / 9f, 1f, 9f / 16f)) {
            for (fill in listOf(false, true)) for (visible in listOf(false, true)) {
                val result = MonitorLayoutPolicy.portrait(width, height, if (width < 600) 44f else 0f, 34f,
                    fill, visible, aspect)
                assertTrue(result.values.maxY <= result.system.y - 4f + .01f)
                assertTrue(result.system.maxY <= height)
                assertEquals(width / 2f, result.picture.midX, .01f)
                assertTrue(result.picture.width <= width + .01f)
                assertTrue(result.picture.height > 0f)
                assertTrue(result.controlsFloor <= result.values.y)
                if (!visible) assertEquals(0f, result.values.height)
                if (width >= 600) assertTrue(result.picture.maxY <= result.controlsFloor + .01f)
            }
        }
    }

    @Test
    fun fitPreservesRealSourceAspectAndFillExpandsTheWell() {
        val fit = MonitorLayoutPolicy.portrait(393f, 852f, 44f, 34f, false, true, 16f / 9f)
        val fill = MonitorLayoutPolicy.portrait(393f, 852f, 44f, 34f, true, true, 16f / 9f)
        assertEquals(16f / 9f, fit.picture.width / fit.picture.height, .001f)
        assertEquals(9f / 16f, fill.picture.width / fill.picture.height, .001f)
        assertEquals(fit.values, fill.values)
        assertEquals(fit.system, fill.system)
    }

    @Test
    fun tabletVerticalPictureFitsAvailableHeightWithoutStretching() {
        val layout = MonitorLayoutPolicy.portrait(744f, 1133f, 0f, 34f, true, true, 9f / 16f)
        assertTrue(layout.picture.x > 0f)
        assertEquals(9f / 16f, layout.picture.width / layout.picture.height, .001f)
        assertEquals(layout.status.maxY, layout.picture.y, .01f)
        assertEquals(layout.controlsFloor, layout.picture.maxY, .01f)
    }

    @Test
    fun phoneReadoutsUseThreeColumnsEvenWhenOneCapabilityIsAbsent() {
        assertEquals(3, MonitorLayoutPolicy.valueColumns(6, portrait = true, tablet = false))
        assertEquals(3, MonitorLayoutPolicy.valueColumns(5, portrait = true, tablet = false))
        assertEquals(6, MonitorLayoutPolicy.valueColumns(6, portrait = true, tablet = true))
        assertEquals(6, MonitorLayoutPolicy.valueColumns(6, portrait = false, tablet = false))
    }

    @Test
    fun phonePortraitReadoutsKeepThreeColumnsAtAnyCount() {
        assertEquals(3, MonitorLayoutPolicy.valueColumns(7, portrait = true, tablet = false))
        assertEquals(3, MonitorLayoutPolicy.valueColumns(9, portrait = true, tablet = false))
        assertEquals(9, MonitorLayoutPolicy.valueColumns(9, portrait = false, tablet = false))
        assertEquals(3, MonitorLayoutPolicy.valueColumns(0, portrait = true, tablet = false))
        assertEquals(1, MonitorLayoutPolicy.valueColumns(0, portrait = false, tablet = false))
    }

    /** Mirrors Swift `phonePortraitValueBandGrowsToFitItsRows` (32 dp tiles, 10 dp gap). */
    @Test
    fun phonePortraitValueBandGrowsToFitItsRows() {
        for (width in listOf(320f, 393f, 440f)) for (count in 1..9) {
            val layout = MonitorLayoutPolicy.fieldMonitor(width, width * 2.17f, safeTop = 59f, safeBottom = 34f,
                valueCount = count)
            val rows = (count + 2) / 3
            val label = "$width $count"
            assertTrue(layout.values.height >= rows * 32f + (rows - 1) * 10f, label)
            assertTrue((layout.values.width - 2 * 14f) / 3f >= 44f, label)
            assertTrue(layout.values.maxY <= layout.system.y, label)
            for (rect in listOf(layout.assists, layout.stick, layout.aspectToggle, layout.picture)) {
                assertTrue(rect.maxY <= layout.values.y, label)
            }
        }
    }

    /**
     * S15-001 (#476): the window decides phone or tablet, never the device. A book-style foldable
     * takes the tablet layout on its open screen and the phone layout on its narrow cover screen;
     * split screen takes the phone layout. Folding and unfolding give the same layout every time
     * for the same window. Same table as Swift `FieldMonitorLayoutTests`.
     */
    @Test
    fun aFoldableTakesTheLayoutOfTheWindowItHas() {
        val windows = listOf(
            Triple(360f, 780f, false), Triple(780f, 360f, false), // a narrow cover screen
            Triple(412f, 915f, false), Triple(915f, 412f, false), // a wide cover screen
            Triple(673f, 841f, true), Triple(841f, 673f, true), // an open inner screen
            Triple(884f, 1104f, true), Triple(1104f, 884f, true), // a larger open inner screen
            Triple(320f, 1180f, false), Triple(590f, 820f, false), // narrow and half split screen
            Triple(678f, 820f, true), Triple(820f, 1180f, true), // two-thirds split, full screen
            Triple(600f, 600f, true), Triple(599f, 900f, false),
        )
        for ((width, height, tablet) in windows) {
            val label = "${width}x$height"
            assertEquals(tablet, MonitorLayoutPolicy.isLargeScreen(width, height), label)
            val layout = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 24f, safeBottom = 20f)
            assertEquals(tablet, layout.tablet, label)
            assertEquals(MonitorLayoutPolicy.recordSize(tablet), layout.record.width, label)
            val multiview = MultiviewPresentationLayout.compute(width, height,
                arrangement = MultiviewArrangement.GRID, selected = 0)
            assertEquals(tablet, multiview.tablet, label)
        }
        val closed = MonitorLayoutPolicy.fieldMonitor(412f, 915f, safeTop = 24f, safeBottom = 20f)
        val open = MonitorLayoutPolicy.fieldMonitor(673f, 841f, safeTop = 24f, safeBottom = 20f)
        repeat(2) {
            assertEquals(open, MonitorLayoutPolicy.fieldMonitor(673f, 841f, safeTop = 24f, safeBottom = 20f))
            assertEquals(closed, MonitorLayoutPolicy.fieldMonitor(412f, 915f, safeTop = 24f, safeBottom = 20f))
        }
        assertFalse(MonitorLayoutPolicy.isLargeScreen(Float.NaN, 900f))
        assertFalse(MonitorLayoutPolicy.isLargeScreen(Float.POSITIVE_INFINITY, 900f))
    }

    /** Six or fewer values keep the two-row band; tablets and landscape keep one row at any count. */
    @Test
    fun valueCountChangesOnlyAPortraitPhoneWithMoreThanTwoRows() {
        for ((width, height) in listOf(393f to 852f, 852f to 393f, 820f to 1180f, 1180f to 820f)) {
            val base = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 59f, safeBottom = 34f)
            for (count in 0..12) {
                if (count > 6 && width < height && minOf(width, height) < 600f) continue
                assertEquals(base,
                    MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 59f, safeBottom = 34f, valueCount = count),
                    "${width}x$height $count")
            }
        }
        val base = MonitorLayoutPolicy.fieldMonitor(393f, 852f, safeTop = 59f, safeBottom = 34f)
        val nine = MonitorLayoutPolicy.fieldMonitor(393f, 852f, safeTop = 59f, safeBottom = 34f, valueCount = 9)
        assertEquals(base.values.height + MonitorLayoutPolicy.VALUE_ROW_PITCH, nine.values.height, .01f)
        assertEquals(base.values.maxY, nine.values.maxY, .01f)
        assertEquals(base.system, nine.system)
        assertEquals(base.record, nine.record)
    }

    /**
     * S13-022: the camera values size grows or shrinks only the values band, on its bottom edge;
     * the record button, system bar and status row keep their place and size. Out-of-range sizes
     * clamp to 70 and 160%. Same table as Swift `FieldMonitorLayoutTests`.
     */
    @Test
    fun cameraValuesSizeScalesOnlyTheValuesBand() {
        for ((width, height) in listOf(393f to 852f, 852f to 393f, 820f to 1180f, 1180f to 820f)) {
            val base = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 59f, safeBottom = 34f)
            assertEquals(1f, base.interfaceScale)
            assertEquals(base,
                MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 59f, safeBottom = 34f, interfaceScale = 1f))
            for (scale in listOf(.7f, 1.25f, 1.6f)) {
                val scaled = MonitorLayoutPolicy.fieldMonitor(width, height, safeTop = 59f, safeBottom = 34f,
                    interfaceScale = scale)
                val label = "${width}x$height $scale"
                assertEquals(base.values.height * scale, scaled.values.height, .01f, label)
                assertEquals(base.values.maxY, scaled.values.maxY, .01f, label)
                assertEquals(base.values.width, scaled.values.width, label)
                assertEquals(base.record, scaled.record, label)
                assertEquals(base.system, scaled.system, label)
                assertEquals(base.status, scaled.status, label)
                assertEquals(base.settings, scaled.settings, label)
                if (scaled.portrait) {
                    for (rect in listOf(scaled.assists, scaled.stick, scaled.aspectToggle)) {
                        assertTrue(rect.maxY <= scaled.values.y + .01f, label)
                    }
                }
            }
        }
        assertEquals(1.6f, MonitorLayoutPolicy.fieldMonitor(393f, 852f, interfaceScale = 3f).interfaceScale)
        assertEquals(.7f, MonitorLayoutPolicy.fieldMonitor(393f, 852f, interfaceScale = .1f).interfaceScale)
        assertEquals(1f, MonitorLayoutPolicy.fieldMonitor(393f, 852f, interfaceScale = Float.NaN).interfaceScale)
        assertEquals(0f,
            MonitorLayoutPolicy.fieldMonitor(393f, 852f, showsValues = false, interfaceScale = 1.6f).values.height)
    }

    @Test
    fun pageSlotsStayTwoAcrossPortraitAndLandscape() {
        assertTrue(MonitorPageLayoutPolicy.portrait(390f, 844f))
        assertTrue(!MonitorPageLayoutPolicy.portrait(844f, 390f))
        assertEquals("nav", MonitorPageLayoutPolicy.NAV)
        assertEquals("body", MonitorPageLayoutPolicy.BODY)
        assertEquals(170f, MonitorPageLayoutPolicy.LANDSCAPE_NAV_WIDTH)
        val portrait = MonitorPageLayoutPolicy.slots(390f, 844f, 56f)
        val landscape = MonitorPageLayoutPolicy.slots(844f, 390f, 56f)
        assertEquals(0f, portrait.bodyX)
        assertTrue(portrait.bodyH > 0f)
        assertEquals(MonitorPageLayoutPolicy.LANDSCAPE_NAV_WIDTH + MonitorPageLayoutPolicy.GAP, landscape.bodyX)
        assertEquals(390f, landscape.bodyH)
        assertTrue(landscape.bodyW > 0f)
        // 530×500 landscape minus a 54dp Back + 10dp gap leaves 466×500 for regions.
        assertTrue(MonitorPageLayoutPolicy.portrait(466f, 500f))
        val nearSquare = MonitorPageLayoutPolicy.slots(466f, 500f, portrait = false)
        assertEquals(170f, nearSquare.navW, .01f)
        assertEquals(500f, nearSquare.navH, .01f)
        assertEquals(180f, nearSquare.bodyX, .01f)
        assertEquals(0f, nearSquare.bodyY, .01f)
        val media = MonitorPageLayoutPolicy.slots(844f, 390f, 56f, navigationWidth = 206f)
        assertEquals(206f, media.navW, .01f)
        assertEquals(216f, media.bodyX, .01f)
        assertEquals(844f - 206f - MonitorPageLayoutPolicy.GAP, media.bodyW, .01f)
        val mediaNear = MonitorPageLayoutPolicy.slots(466f, 500f, portrait = false, navigationWidth = 206f)
        assertEquals(206f, mediaNear.navW, .01f)
        assertEquals(216f, mediaNear.bodyX, .01f)
        assertEquals(0f, mediaNear.bodyY, .01f)
    }

    @Test
    fun assistHostsUseSharedSystemButtonSide() {
        val phoneSide = MonitorLayoutPolicy.systemButtonSize(false)
        val tabletSide = MonitorLayoutPolicy.systemButtonSize(true)
        val phone = MonitorLayoutPolicy.portraitAssists(800f, false)
        assertEquals(8f, phone.x)
        assertEquals(phoneSide + 8f, phone.width)
        assertEquals(phoneSide + 35f, phone.height)
        assertEquals(800f - 16f, phone.maxY, .01f)
        val tablet = MonitorLayoutPolicy.portraitAssists(800f, true)
        assertEquals(8f, tablet.x)
        assertEquals(tabletSide + 8f, tablet.width)
        assertEquals(tabletSide + 35f, tablet.height)
        assertEquals(800f - 16f, tablet.maxY, .01f)
        val landPhone = MonitorLayoutPolicy.landscapeAssists(390f, false)
        assertEquals(14f, landPhone.x)
        assertEquals(phoneSide + MonitorLayoutPolicy.ASSIST_HORIZONTAL_INSETS, landPhone.width)
        assertEquals(phoneSide * 2f + 8f + MonitorLayoutPolicy.ASSIST_SPACING, landPhone.height)
        assertEquals(390f - 8f, landPhone.maxY, .01f)
        val filter = MonitorLayoutPolicy.mediaFilterPopup(956f, 440f, 0f, 59f, 21f, 59f)
        assertTrue(filter.maxY <= 440f - 21f)
        assertTrue(filter.maxX <= 956f - 59f)
        val zeroedTrailing = MonitorLayoutPolicy.mediaFilterPopup(956f, 440f, 0f, 59f, 21f, 0f)
        assertTrue(zeroedTrailing.maxX <= 956f - 59f)
        assertTrue(zeroedTrailing.maxY <= 440f - 21f)
        val compact = MonitorLayoutPolicy.mediaFilterPopup(852f, 393f, 0f, 59f, 21f, 0f)
        assertTrue(compact.maxX <= 852f - 59f)
        assertTrue(compact.maxY <= 393f - 21f)
        assertTrue(compact.height < MonitorLayoutPolicy.MEDIA_FILTER_PREFERRED_HEIGHT)
        assertEquals(31f, MonitorLayoutPolicy.landscapeBottomClearance(21f))
        val landHome = MonitorLayoutPolicy.landscapeAssists(390f, false, safeBottom = 21f)
        assertEquals(390f - 31f, landHome.maxY, .01f)
        val landTablet = MonitorLayoutPolicy.landscapeAssists(744f, true)
        assertEquals(tabletSide + MonitorLayoutPolicy.ASSIST_HORIZONTAL_INSETS, landTablet.width)
        assertEquals(tabletSide * 2f + 8f + MonitorLayoutPolicy.ASSIST_SPACING, landTablet.height)
        assertEquals(744f - 8f, landTablet.maxY, .01f)
    }

    @Test
    fun invalidAspectFallsBackToCinemaWithoutInvalidGeometry() {
        for (aspect in listOf(0f, -1f, Float.NaN, Float.POSITIVE_INFINITY)) {
            val layout = MonitorLayoutPolicy.portrait(393f, 852f, 44f, 34f, false, true, aspect)
            assertEquals(16f / 9f, layout.picture.width / layout.picture.height, .001f)
        }
    }

    @Test
    fun portraitStatusRowSitsBelowTheSafeTopAndTheFeedCentersOnTheCanvas() {
        val notched = MonitorLayoutPolicy.portrait(393f, 852f, 59f, 34f, false, true, 16f / 9f)
        assertEquals(59f, notched.status.y, .05f)
        assertEquals(44f, notched.status.height, .05f)
        assertTrue(notched.status.maxY <= notched.picture.y + .05f)
        assertEquals(852f / 2f, notched.picture.y + notched.picture.height / 2f, .5f)
        assertTrue(notched.picture.maxY < notched.values.y)

        val classic = MonitorLayoutPolicy.portrait(375f, 667f, 20f, 0f, false, true, 16f / 9f)
        assertEquals(20f, classic.status.y, .05f)
        assertTrue(classic.status.maxY <= classic.picture.y + .05f)

        val maxPhone = MonitorLayoutPolicy.portrait(440f, 956f, 62f, 34f, false, true, 16f / 9f)
        assertEquals(62f, maxPhone.status.y, .05f)
        assertTrue(maxPhone.status.maxY <= maxPhone.picture.y + .05f)
        assertEquals(956f / 2f, maxPhone.picture.y + maxPhone.picture.height / 2f, .5f)
        assertTrue(maxPhone.picture.maxY < maxPhone.values.y)
    }
    @Test
    fun portraitToolsStayAnchoredAcrossFitFillAndSourceAspects() {
        for ((width, height, safeTop) in listOf(Triple(393f, 852f, 59f), Triple(744f, 1133f, 0f))) {
            val tablet = minOf(width, height) >= 600f
            for (valuesVisible in listOf(false, true)) {
                val reference = MonitorLayoutPolicy.portrait(width, height, safeTop, 34f,
                    false, valuesVisible, 16f / 9f)
                val assists = MonitorLayoutPolicy.portraitAssists(reference.controlsFloor, tablet)
                val toggle = MonitorLayoutPolicy.portraitAspect(width, reference.controlsFloor)
                for (aspect in listOf(16f / 9f, 1f, 9f / 16f)) {
                    for (fill in listOf(false, true)) {
                        val layout = MonitorLayoutPolicy.portrait(width, height, safeTop, 34f,
                            fill, valuesVisible, aspect)
                        assertEquals(reference.controlsFloor, layout.controlsFloor, .01f)
                        assertEquals(assists, MonitorLayoutPolicy.portraitAssists(layout.controlsFloor, tablet))
                        assertEquals(toggle, MonitorLayoutPolicy.portraitAspect(width, layout.controlsFloor))
                        assertTrue(assists.maxY < layout.values.y)
                        assertTrue(toggle.maxY < layout.values.y)
                    }
                }
            }
        }
    }

    @Test
    fun fitMaxPhonePlacesToolsBelowThePicture() {
        val layout = MonitorLayoutPolicy.portrait(440f, 956f, 62f, 34f, false, true, 16f / 9f)
        val assists = MonitorLayoutPolicy.portraitAssists(layout.controlsFloor, false)
        val toggle = MonitorLayoutPolicy.portraitAspect(440f, layout.controlsFloor)
        assertTrue(layout.picture.maxY < assists.y)
        assertTrue(layout.picture.maxY < toggle.y)
        assertEquals(layout.values.y - 12f, layout.controlsFloor, .01f)
        assertEquals(220f, toggle.midX, .01f)
    }

    @Test
    fun portraitStickZoomGimbalMatchFieldMonitorLayout() {
        val stick = MonitorLayoutPolicy.portraitStick(393f, 700f)
        val zoom = MonitorLayoutPolicy.portraitZoom(stick)
        val gimbal = MonitorLayoutPolicy.portraitGimbal(stick, zoom)
        val headTrack = MonitorLayoutPolicy.headTrack(stick, zoom)
        assertEquals(MonitorRect(276f, 583f, 101f, 101f), stick)
        assertEquals(MonitorRect(276f, 539f, 44f, 36f), zoom)
        assertEquals(MonitorRect(341f, 539f, 36f, 36f), gimbal)
        assertEquals(MonitorRect(333f, 487f, 44f, 44f), headTrack)
    }

    @Test
    fun playbackAssistsUseTheLiveFieldMonitorSlot() {
        val portrait = MonitorLayoutPolicy.fieldMonitorAssists(393f, 852f, 59f, 34f)
        val portraitLive = MonitorLayoutPolicy.portraitAssists(
            MonitorLayoutPolicy.portrait(393f, 852f, 59f, 34f, false, true, 16f / 9f).controlsFloor,
            false,
        )
        assertEquals(portraitLive, portrait)
        val landscape = MonitorLayoutPolicy.fieldMonitorAssists(852f, 393f, 0f, 21f)
        assertEquals(MonitorLayoutPolicy.landscapeAssists(393f, false, 14f, 21f), landscape)
    }

    @Test
    fun landscapePageMirrorsTheLargerCutoutOntoBothSides() {
        assertEquals(59f to 59f, MonitorLayoutPolicy.pageSideInsets(true, 59f, 0f))
        assertEquals(59f to 59f, MonitorLayoutPolicy.pageSideInsets(true, 0f, 59f))
        assertEquals(0f to 34f, MonitorLayoutPolicy.pageSideInsets(false, 0f, 34f))
        assertEquals(0f to 0f, MonitorLayoutPolicy.pageSideInsets(false, 0f, 0f))
    }

    @Test fun tallPhonePicturesCenterInsideViewportWhenChromeCannotFit() {
        listOf(Triple(375f, 667f, 20f), Triple(393f, 852f, 59f), Triple(320f, 600f, 20f))
            .forEach { (width, height, safeTop) ->
                listOf(9f / 16f to false, 16f / 9f to true).forEach { (aspect, fill) ->
                    val layout = MonitorLayoutPolicy.portrait(width, height, safeTop, 0f,
                        fill, true, aspect)
                    assertTrue(layout.picture.height <= height)
                    assertTrue(layout.picture.y >= 0f)
                    assertTrue(layout.picture.maxY <= height + .001f)
                    assertEquals(height / 2f, layout.picture.y + layout.picture.height / 2f, .001f)
                }
            }
    }

    @Test
    fun landscapeFieldMonitorKeepsValuesWhileMovingOuterControlsTowardEdges() {
        val layout = MonitorLayoutPolicy.fieldMonitor(
            874f, 402f, safeLeading = 59f, showsValues = true,
        )
        assertEquals(70f, layout.record.width, .01f)
        assertEquals(874f - 6f - 70f, layout.record.x, .01f)
        assertEquals(402f - 8f - 70f, layout.record.y, .01f)
        assertEquals(43f, layout.values.height, .01f)
        assertEquals(14f + 70f + 28f, layout.values.x, .01f)
        assertEquals(layout.values.x, 874f - layout.values.maxX, .01f)
        assertEquals(12f, layout.lock.x, .01f)
        assertEquals(58f, layout.gauges.width, .01f)
        assertEquals(68f, layout.gauges.height, .01f)
        assertEquals(44f, layout.zoom.width, .01f)
        assertEquals(36f, layout.zoom.height, .01f)
        assertEquals(layout.stick.x, layout.zoom.x, .01f)
        assertEquals(layout.stick.maxX - 36f, layout.gimbal.x, .01f)
        assertTrue(layout.stick.maxX <= layout.record.x + .05f)
        assertEquals(8f, MonitorLayoutPolicy.landscapeBottomClearance(0f), .01f)
        // Galaxy S25 landscape (780 x 360 dp): telemetry pills stay off the 16:9 picture.
        val s25 = MonitorLayoutPolicy.fieldMonitor(780f, 360f, safeLeading = 59f, hasDisplayCutout = true)
        assertTrue(s25.gauges.maxX <= s25.picture.x + .01f)
    }

    @Test fun appBadgeClearsTheLockGaugesAndStatus() {
        // Swift twin: FieldMonitorLayoutTests. A tap on an app status badge (the gyro pill) never
        // reaches the interface lock (ZT-06).
        val sizes = listOf(667f to 375f, 852f to 393f, 956f to 440f, 1180f to 820f, 1366f to 1024f,
            375f to 667f, 393f to 852f, 440f to 956f, 820f to 1180f, 1024f to 1366f)
        for ((w, h) in sizes) {
            val portrait = h > w
            for (cutout in listOf("none", "leading", "trailing")) {
                val layout = if (portrait) {
                    MonitorLayoutPolicy.fieldMonitor(w, h, safeTop = if (cutout == "none") 24f else 59f, safeBottom = 34f,
                        hasDisplayCutout = cutout != "none")
                } else {
                    MonitorLayoutPolicy.fieldMonitor(w, h, safeLeading = if (cutout == "leading") 59f else 0f,
                        safeBottom = 21f, safeTrailing = if (cutout == "trailing") 59f else 0f,
                        hasDisplayCutout = cutout != "none")
                }
                val badge = layout.appBadge
                val label = "${w}x$h $cutout"
                assertEquals(MONITOR_MIN_TAP_TARGET_DP, badge.height, label)
                assertTrue(badge.width >= 160f, label)
                assertTrue(badge.x >= 0f && badge.maxX <= w, label)
                for (reserved in listOf(layout.lock, layout.gauges, layout.telemetry, layout.status, layout.settings,
                    layout.media, layout.display, layout.record)) {
                    assertFalse(badge.intersects(reserved), "$label $reserved")
                }
            }
        }
    }

    @Test fun landscapeLinkPillTouchTargetClearsTheLock() {
        // Swift twin: FieldMonitorLayoutTests; the link pill pads to the 44 dp floor around its drawn height.
        for ((w, h) in listOf(874f to 402f, 780f to 360f, 1194f to 834f)) {
            val tablet = minOf(w, h) >= 600f
            val layout = MonitorLayoutPolicy.fieldMonitor(w, h, safeLeading = if (tablet) 0f else 59f)
            val pad = (MONITOR_MIN_TAP_TARGET_DP - MonitorLayoutPolicy.telemetryGaugeHeight(tablet)) / 2f
            assertTrue(layout.gauges.y - pad >= layout.lock.maxY - .01f, "${w}x$h: link pill target overlaps the lock")
        }
    }


    @Test fun fieldMonitorPhoneRestoresCompactTelemetryWithoutChangingThePicture() {
        for (width in listOf(320f, 360f, 440f)) {
            val legacy = MonitorLayoutPolicy.portrait(width, 956f, 59f, 34f, false, true, 16f / 9f)
            val field = MonitorLayoutPolicy.fieldMonitor(width, 956f, safeTop = 59f, safeBottom = 34f,
                safeLeading = 20f, safeTrailing = 20f)
            assertEquals(53f, field.status.y, .05f)
            assertEquals(26f, field.telemetry.y, .05f)
            assertTrue(field.telemetry.midY < field.status.midY)
            assertTrue(field.status.x >= 28f)
            assertEquals(legacy.picture, field.picture)
        }
    }
}
