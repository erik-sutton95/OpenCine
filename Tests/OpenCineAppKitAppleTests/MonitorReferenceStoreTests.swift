#if os(iOS)
    import CoreGraphics
    import Foundation
    import OpenCineAppKitApple
    import Testing

    struct MonitorReferenceStoreTests {
        /// Issue #466: Blink joins Blend and Split, with a one second interval by default.
        @MainActor @Test func blinkIsTheThirdModeWithAOneSecondInterval() {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let store = MonitorReferenceStore(directory: directory)
            #expect(MonitorReferenceStore.Mode.allCases.map(\.rawValue) == ["Blend", "Split", "Blink"])
            #expect(store.mode == .blend && store.blinkInterval == 1.0)
        }

        @MainActor @Test func rotatedReferenceSurvivesRestartAndFailedReplacement() async throws {
            let directory = FileManager.default.temporaryDirectory.appending(
                path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let context = try #require(
                CGContext(
                    data: nil, width: 16, height: 9, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
            let image = try #require(context.makeImage())
            let store = MonitorReferenceStore(directory: directory)
            // A failed Playback save neither saves nor arms the comparison.
            await store.save(arming: true) { nil }
            #expect(store.saved == nil)
            #expect(store.failed)
            #expect(!store.visible)
            store.dismissFailure()
            // A Playback save arms the reference for Live View (Compose: `showOnSave`).
            await store.save(arming: true) {
                .init(image: image, displayAspect: 9.0 / 16, orientation: .right)
            }
            let saved = try #require(store.saved)
            #expect(saved.image.width == 9)
            #expect(saved.image.height == 16)
            #expect(store.visible)
            #expect(!store.failed)
            store.visible = false

            await store.save(arming: true) { nil }
            #expect(store.saved?.displayAspect == 9.0 / 16)
            #expect(store.failed)
            #expect(!store.visible)

            let reopened = MonitorReferenceStore(directory: directory)
            #expect(reopened.saved?.image.height == 16)
            #expect(reopened.saved?.displayAspect == 9.0 / 16)
            #expect(!reopened.visible)
            #expect(reopened.blend == 0.5)
            #expect(reopened.divider == 0.5)
        }
    }
#endif
