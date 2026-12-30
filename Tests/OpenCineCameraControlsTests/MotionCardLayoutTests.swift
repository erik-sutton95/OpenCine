#if os(iOS)
    import CoreGraphics
    import Testing

    @testable import OpenCineCameraControls

    @Suite struct MotionCardLayoutTests {
        /// Header, settings, status and buttons, as the Phone tab stacks them.
        private func heights(settings: CGFloat, maximum: CGFloat) -> [CGFloat] {
            MotionCardLayout.heights(
                [(80, false), (settings, true), (40, false), (68, false)], maximum: maximum)
        }

        @Test func aShortTabTakesOnlyItsOwnHeight() {
            #expect(heights(settings: 120, maximum: 420) == [80, 120, 40, 68])
        }

        @Test func aLongTabGivesUpSettingsAndKeepsItsButtons() {
            #expect(heights(settings: 600, maximum: 420) == [80, 232, 40, 68])
            // A row to scroll stays even when the fixed rows leave no room.
            #expect(heights(settings: 600, maximum: 200) == [80, 44, 40, 68])
        }
    }
#endif
