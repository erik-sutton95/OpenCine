import Foundation
import Testing

@testable import OpenCineNikon

/// #455: custom Picture Control slots read by their stored names (Nikon MTP spec, ZR).
@Suite struct NikonPictureControlNamesTests {
    /// One PictureControl DataSet: BasePictureControl, a 20-byte NUL-padded name, the rest zero.
    private func dataSet(base: UInt16, name: String, curve: Bool = false) -> [UInt8] {
        var bytes = [UInt8(base & 0xFF), UInt8(base >> 8)]
        let ascii = Array(name.utf8.prefix(19))
        bytes += ascii + [UInt8](repeating: 0, count: 20 - ascii.count)
        bytes += [UInt8](repeating: 0, count: 14)
        if curve { bytes[35] = 1; bytes += [UInt8](repeating: 0x7F, count: 578) }
        return bytes
    }

    private func element(item: UInt16, name: String, curve: Bool = false, sizeCountsItself: Bool = true)
        -> [UInt8]
    {
        let current = dataSet(base: 1, name: name, curve: curve)
        let defaults = dataSet(base: 1, name: "DEFAULT", curve: curve)
        let body = [UInt8(item & 0xFF), UInt8(item >> 8)] + defaults + current
        let size = UInt16(body.count + (sizeCountsItself ? 2 : 0))
        return [UInt8(size & 0xFF), UInt8(size >> 8)] + body
    }

    private func list(_ elements: [[UInt8]]) -> Data {
        let count = UInt32(elements.count)
        return Data((0..<4).map { UInt8((count >> ($0 * 8)) & 0xFF) } + elements.flatMap { $0 })
    }

    @Test func theListGivesEveryCustomSlotItsCurrentName() throws {
        let reply = list([
            element(item: 1, name: "STANDARD"),
            element(item: 203, name: "MY LOOK"),
            element(item: 205, name: "FILM-02", curve: true, sizeCountsItself: false),
            element(item: 302, name: "RECIPE"),
        ])
        let names = try #require(NikonPictureControlNames.parseList(reply))
        // Built-ins keep their own labels; only custom and cloud slots are named.
        #expect(names.names == [203: "MY LOOK", 205: "FILM-02", 302: "RECIPE"])
    }

    @Test func aCutShortOrUnknownElementIsNoList() {
        #expect(NikonPictureControlNames.parseList(Data([1, 0])) == nil)
        var reply = [UInt8](list([element(item: 203, name: "MY LOOK")]))
        reply.removeLast(10)
        #expect(NikonPictureControlNames.parseList(Data(reply)) == nil)
        let odd = Data([1, 0, 0, 0, 10, 0, 203, 0] + [UInt8](repeating: 0, count: 8))
        #expect(NikonPictureControlNames.parseList(odd) == nil)
        #expect(NikonPictureControlNames.parseList(list([])) == NikonPictureControlNames())
    }

    @Test func oneDataSetNamesASlotAndAnUnusedSlotHasNone() {
        #expect(
            NikonPictureControlNames.registrationName(inDataSet: Data(dataSet(base: 3, name: "  VIVID+ ")))
                == "VIVID+")
        #expect(
            NikonPictureControlNames.registrationName(inDataSet: Data(dataSet(base: 0, name: "OLD")))
                == nil)
        #expect(NikonPictureControlNames.registrationName(inDataSet: Data([1, 0, 65])) == nil)
        #expect(
            NikonPictureControlNames.registrationName(inDataSet: Data(dataSet(base: 1, name: "")))
                == nil)
    }

    @Test func namesReplaceSlotNumbersAndWriteBackAsTheSlot() {
        let names = NikonPictureControlNames(names: [203: "MY LOOK", 302: "RECIPE", 1: "IGNORED"])
        #expect(names.display("Custom 3") == "MY LOOK")
        #expect(names.display("Cloud 2") == "RECIPE")
        #expect(names.display("Custom 4") == "Custom 4")
        #expect(names.display("Standard") == "Standard")
        #expect(names.display(nil as String?) == nil)
        #expect(
            names.display(["Standard", "Custom 3", "Custom 4"]) == ["Standard", "MY LOOK", "Custom 4"])
        #expect(names.numbered("MY LOOK") == "Custom 3")
        #expect(names.numbered("RECIPE") == "Cloud 2")
        #expect(names.numbered("Custom 4") == "Custom 4")
        #expect(names.numbered("Standard") == "Standard")
        let write = PTPCameraPropertyWrite.request(
            control: .stillPictureControl, label: names.numbered("MY LOOK"))
        #expect(write?.data == Data([203, 0]))
    }

    @Test func aNameThatReadsLikeAnotherEntryKeepsItsSlotNumber() {
        let names = NikonPictureControlNames(names: [
            201: "standard", 202: "LOOK", 203: "look", 204: "Custom 9", 205: "UNIQUE",
        ])
        #expect(names.display("Custom 1") == "standard (Custom 1)")
        #expect(names.display("Custom 2") == "LOOK (Custom 2)")
        #expect(names.display("Custom 3") == "look (Custom 3)")
        #expect(names.display("Custom 4") == "Custom 9 (Custom 4)")
        #expect(names.display("Custom 5") == "UNIQUE")
        #expect(names.numbered("look (Custom 3)") == "Custom 3")
        #expect(names.numbered("Custom 9 (Custom 4)") == "Custom 4")
    }

    @Test func thePhotoStripShowsTheStoredName() {
        let snapshot = PTPCameraPropertySnapshot()
            .applying(property: .activePicCtrlItem, data: Data([203, 0]))
        func profile(_ names: NikonPictureControlNames) -> String? {
            snapshot.photographyCaptureValues(pictureControlNames: names)
                .first { $0.label == "PROFILE" }?.value
        }
        #expect(profile(NikonPictureControlNames()) == "Custom 3")
        #expect(profile(NikonPictureControlNames(names: [203: "MY LOOK"])) == "MY LOOK")
        #expect(
            snapshot.photographyCaptureValues.first { $0.label == "PROFILE" }?.value == "Custom 3")
        let standard = PTPCameraPropertySnapshot()
            .applying(property: .activePicCtrlItem, data: Data([1, 0]))
        #expect(
            standard.photographyCaptureValues(pictureControlNames: NikonPictureControlNames(names: [203: "X"]))
                .first { $0.label == "PROFILE" }?.value == "SD")
    }

    @Test func theVideoMenuReadsItsOwnPictureControl() {
        #expect(PTPCameraPropertyDecoders.moviePictureControl(100) == "Same as photo")
        #expect(PTPCameraPropertyDecoders.moviePictureControl(7) == "Flat")
        #expect(PTPCameraPropertyDecoders.moviePictureControl(203) == "Custom 3")
        let snapshot = PTPCameraPropertySnapshot()
            .applying(property: .movieActivePicCtrlItem, data: Data([203, 0]))
            .applying(property: .activePicCtrlItem, data: Data([1, 0]))
        #expect(snapshot.moviePictureControl == "Custom 3")
        #expect(snapshot.pictureControl == "Standard")
        #expect(PTPPropertyCode.liveMonitorPollOrder.contains(.movieActivePicCtrlItem))
        #expect(PTPPropertyCode.isMonitoredChange(.movieActivePicCtrlItem))
    }

    @Test func theRenameEventNamesItsMenu() {
        #expect(
            PTPEvent(eventCode: 0xC10B, parameters: [203, 1]).changedPictureControlIsVideo == true)
        #expect(
            PTPEvent(eventCode: 0xC10B, parameters: [203, 0]).changedPictureControlIsVideo == false)
        #expect(PTPEvent(eventCode: 0x4006, parameters: [0xD200]).changedPictureControlIsVideo == nil)
    }
}
