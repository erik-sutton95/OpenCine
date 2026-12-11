import Foundation
import Testing

@testable import OpenCineNikon

/// #457: the lens line shows range, maximum aperture and, on a zoom, the current focal length.
@Suite struct NikonLensLineTests {
    private func snapshot(_ reads: [(PTPPropertyCode, [UInt8])]) -> PTPCameraPropertySnapshot {
        reads.reduce(PTPCameraPropertySnapshot()) { $0.applying(property: $1.0, data: Data($1.1)) }
    }

    private func u32(_ value: UInt32) -> [UInt8] { ByteCoding.uint32LE(value) }
    private func u16(_ value: UInt16) -> [UInt8] { ByteCoding.uint16LE(value) }

    @Test func aZoomShowsWhereItIsSet() {
        let zoom = snapshot([
            (.lensFocalMin, u32(2_400)), (.lensFocalMax, u32(7_000)),
            (.lensApertureMin, u16(400)), (.lensApertureMax, u16(400)),
            (.focalLength, u32(3_500)), (.lensSort, [1]), (.lensID, u16(0x00A3)),
        ])
        #expect(zoom.lensLine == "24-70mm f/4 \u{00B7} 35mm")
        // The identity the lens-change checks and focus-rack safety compare stays put.
        #expect(zoom.lens == "24-70mm f/4")
        #expect(zoom.focalLength == "35 mm")
        #expect(zoom.lensID == 0x00A3)
        #expect(zoom.cpuLensMounted == true)
        let zoomed = zoom.applying(property: .focalLength, data: Data(u32(7_000)))
        #expect(zoomed.lensLine == "24-70mm f/4 \u{00B7} 70mm")
        #expect(zoomed.lens == zoom.lens)
    }

    @Test func aVariableApertureZoomNamesBothEnds() {
        let zoom = snapshot([
            (.lensFocalMin, u32(1_800)), (.lensFocalMax, u32(14_000)),
            (.lensApertureMin, u16(350)), (.lensApertureMax, u16(630)),
            (.focalLength, u32(5_250)),
        ])
        #expect(zoom.lensLine == "18-140mm f/3.5-6.3 \u{00B7} 52.5mm")
    }

    @Test func aPrimeShowsNoCurrentFocalLength() {
        let prime = snapshot([
            (.lensFocalMin, u32(5_000)), (.lensFocalMax, u32(5_000)),
            (.lensApertureMin, u16(120)), (.lensApertureMax, u16(120)),
            (.focalLength, u32(5_000)),
        ])
        #expect(prime.lensLine == "50mm f/1.2")
    }

    @Test func noCPULensHidesTheUndefinedFigures() {
        let manual = snapshot([
            (.lensFocalMin, u32(2_400)), (.lensFocalMax, u32(7_000)), (.lensSort, [0]),
            (.lensID, u16(0)),
        ])
        #expect(manual.lensLine == "No CPU lens")
        #expect(manual.cpuLensMounted == false)
        // A focal length outside the range (a stale read across a lens swap) is left out.
        let swapped = snapshot([
            (.lensFocalMin, u32(2_400)), (.lensFocalMax, u32(7_000)), (.focalLength, u32(20_000)),
        ])
        #expect(swapped.lensLine == "24-70mm")
        #expect(PTPCameraPropertySnapshot().lensLine == nil)
    }

    @Test func aLensSwapIsSeenEvenWhenTheMarkingIsTheSame() {
        let marking: [(PTPPropertyCode, [UInt8])] = [
            (.lensFocalMin, u32(2_400)), (.lensFocalMax, u32(7_000)), (.lensApertureMin, u16(280)),
        ]
        let first = snapshot(marking + [(.lensID, u16(0x00A3)), (.lensSort, [1])])
        let sameDesign = snapshot(marking + [(.lensID, u16(0x00A3)), (.lensSort, [1])])
        let otherDesign = snapshot(marking + [(.lensID, u16(0x00B8)), (.lensSort, [1])])
        #expect(!first.lensDiffers(from: sameDesign))
        #expect(first.lensDiffers(from: otherDesign))
        // A lens ID not read yet on one side is not a swap.
        #expect(!snapshot(marking).lensDiffers(from: first))
        // Swapping to a non-CPU lens can leave the old range in place.
        #expect(first.lensDiffers(from: snapshot(marking + [(.lensID, u16(0)), (.lensSort, [0])])))
        #expect(first.lensDiffers(from: snapshot([(.lensFocalMin, u32(5_000))])))
    }

    @Test func theMonitorShowsTheLensLineAndPollsItsProperties() {
        let zoom = snapshot([
            (.lensFocalMin, u32(2_400)), (.lensFocalMax, u32(7_000)),
            (.lensApertureMin, u16(280)), (.focalLength, u32(5_000)),
        ])
        let state = CameraDisplayState.blank.applyingCameraProperties(zoom)
        #expect(state.lens == "24-70mm f/2.8 \u{00B7} 50mm")
        // The IRIS ladder still starts at the lens's marked maximum aperture.
        #expect(state.availableApertures.first == "f/2.8")
        let variable = CameraDisplayState.blank.applyingCameraProperties(snapshot([
            (.lensFocalMin, u32(1_800)), (.lensFocalMax, u32(14_000)),
            (.lensApertureMin, u16(350)), (.lensApertureMax, u16(630)), (.focalLength, u32(5_250)),
        ]))
        #expect(variable.availableApertures.first == "f/3.5")
        #expect(CameraDisplayState.blank.applyingCameraProperties(snapshot([
            (.lensSort, [0]),
        ])).availableApertures.count == PTPCameraPropertyDecoders.availableApertures(forLens: nil).count)
        for property in [PTPPropertyCode.lensApertureMax, .lensSort, .lensID] {
            #expect(PTPPropertyCode.liveMonitorPollOrder.contains(property))
        }
    }
}
