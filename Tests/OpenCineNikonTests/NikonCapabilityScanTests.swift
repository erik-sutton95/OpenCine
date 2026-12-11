import Foundation
import Testing

@testable import OpenCineNikon

/// SIMULATED bodies: the scan's read order, what it keeps, and what it never reads out.
@Suite struct NikonCapabilityScanTests {
    @Test func aScanAskedForWhileRecordingReadsNothing() {
        var scanner = NikonCapabilityScanner(isRecording: true)
        #expect(scanner.nextRequest(now: 0) == nil)
        #expect(scanner.report.stop == .recording)
        #expect(scanner.report.rendered.contains("stop=recording"))
    }

    @Test func aGenerationThreeBodyIsReadListsFirstThenOneDescriptorPerProperty() {
        let body = ScriptedBody(
            operations: [0x1001, 0x1014, 0x9439, 0x943A, 0x9423],
            properties: [0x5001],
            vendorOperations: [0x9201, 0x9202],
            vendorProperties: [0xD1BC, 0x0001_D35A])
        let (requests, report) = body.scan()
        #expect(
            requests == [
                .init(operation: .getDeviceInfo, parameters: []),
                .init(operation: .getVendorCodes, parameters: [0x09]),
                .init(operation: .getVendorCodes, parameters: [0x0D]),
                .init(operation: .getLiveViewCompressedSize, parameters: []),
                .init(operation: .getDevicePropDesc, parameters: [0x5001]),
                .init(operation: .getDevicePropDesc, parameters: [0xD1BC]),
                .init(operation: .getDevicePropDescEx, parameters: [0x0001_D35A]),
            ])
        #expect(report.stop == nil)
        #expect(report.vendorOperations == [0x9201, 0x9202])
        #expect(report.liveViewCompressedSize == 0x0002_0000)
        #expect(report.descriptors.count == 3)
        #expect(report.rendered.contains("vendorOperations(2): 0x9201 0x9202"))
        #expect(report.rendered.contains("liveViewCompressedSize=131072"))
    }

    @Test func anOlderBodyUsesTheTwoByteVendorListAndNoExtendedReads() {
        let body = ScriptedBody(
            operations: [0x1001, 0x1014, 0x90CA], properties: [0x5001],
            vendorProperties: [0xD1BC])
        let (requests, report) = body.scan()
        #expect(
            requests.map(\.operation) == [
                .getDeviceInfo, .getVendorPropCodes, .getDevicePropDesc, .getDevicePropDesc,
            ])
        #expect(report.vendorOperations == nil)
        #expect(report.liveViewCompressedSize == nil)
    }

    @Test func aDescriptorPrintsTypeAccessFormAndCurrentValue() throws {
        var dataset = Data([0xBC, 0xD1, 0x02, 0x00, 0x01, 0x00, 0x05, 0x02, 0x06, 0x00])
        dataset += Data([0, 1, 2, 3, 4, 5])
        let descriptor = try #require(
            NikonCapabilityScanDescriptor.parse(dataset, code: 0xD1BC, extended: false))
        #expect(
            descriptor.rendered
                == "0xD1BC u8 rw enum[6]{0x00,0x01,0x02,0x03,0x04,0x05} cur=0x05 (liveViewImageCompression)")

        // GetDevicePropDescEx carries the 4-byte code; a range prints min..max/step.
        var extended = Data(ByteCoding.uint32LE(0x0001_D35A)) + Data(ByteCoding.uint16LE(0x0004))
        extended += Data([0x00]) + Data(ByteCoding.uint16LE(1)) + Data(ByteCoding.uint16LE(7))
        extended += Data([0x01]) + Data(ByteCoding.uint16LE(0)) + Data(ByteCoding.uint16LE(10))
        extended += Data(ByteCoding.uint16LE(1))
        let range = try #require(
            NikonCapabilityScanDescriptor.parse(extended, code: 0x0001_D35A, extended: true))
        #expect(range.rendered == "0x1D35A u16 ro range=0x0000..0x000A/0x0001 cur=0x0007")
    }

    /// Strings hold owner, copyright and network names: the scan prints the type, never the text.
    @Test func aStringPropertyIsDescribedWithoutItsValue() throws {
        let descriptor = try #require(
            NikonCapabilityScanDescriptor.parse(
                ScriptedBody.stringDescriptor(code: 0xD0A0, value: "Studio Wi-Fi Owner"),
                code: 0xD0A0, extended: false))
        #expect(descriptor.current == nil)
        #expect(descriptor.rendered.hasPrefix("0xD0A0 str rw none"))
        #expect(!descriptor.rendered.contains("Studio"))
    }

    @Test func theSerialNumberAndStringValuesNeverReachTheReport() {
        let body = ScriptedBody(
            operations: [0x1001, 0x1014], properties: [0x5011], serial: "SN6002199",
            stringValue: "Studio Wi-Fi Owner")
        let rendered = body.scan().report.rendered
        #expect(!rendered.contains("6002199"))
        #expect(!rendered.contains("Studio"))
        #expect(rendered.contains("0x5011 str"))
    }

    @Test func aRefusedDescriptorIsListedAndTheScanGoesOn() {
        let body = ScriptedBody(
            operations: [0x1001, 0x1014], properties: [0x5001, 0x5003],
            refusedCodes: [0x5001])
        let report = body.scan().report
        #expect(report.refusals == [0x5001: .unknown])
        #expect(report.descriptors.map(\.code) == [0x5003])
        #expect(report.rendered.contains("0x5001 refused=0x"))
    }

    @Test func aLostLinkEndsTheScanAndCountsWhatWasNotRead() {
        var scanner = NikonCapabilityScanner(isRecording: false)
        let body = ScriptedBody(
            operations: [0x1001, 0x1014], properties: [0x5001, 0x5003, 0x5005])
        var reads = 0
        while let request = scanner.nextRequest(now: 0) {
            reads += 1
            scanner.record(reads == 3 ? .linkFailed : body.answer(request))
        }
        #expect(scanner.report.stop == .linkLost)
        #expect(scanner.report.descriptors.count == 1)
        #expect(scanner.report.unread == 2)
    }

    @Test func descriptorsStopAtTheTimeBudgetAndSaySo() {
        var scanner = NikonCapabilityScanner(isRecording: false)
        let body = ScriptedBody(
            operations: [0x1001, 0x1014], properties: [0x5001, 0x5003, 0x5005, 0x5007])
        var now = 0.0
        while let request = scanner.nextRequest(now: now) {
            scanner.record(body.answer(request))
            now += 8
        }
        #expect(scanner.report.stop == .timeBudget)
        #expect(scanner.report.descriptors.count == 3)
        #expect(scanner.report.unread == 1)
        #expect(scanner.report.rendered.contains("stop=timeBudget"))
    }

    @Test func aRefusedDeviceInfoEndsTheScan() {
        var scanner = NikonCapabilityScanner(isRecording: false)
        _ = scanner.nextRequest(now: 0)
        scanner.record(.answered(.unknown, Data()))
        #expect(scanner.nextRequest(now: 0) == nil)
        #expect(scanner.report.stop == .deviceInfoRefused)
    }
}

/// A body that answers the scan's reads from a script.
private struct ScriptedBody {
    var operations: [UInt16]
    var properties: [UInt16]
    var vendorOperations: [UInt32] = []
    var vendorProperties: [UInt32] = []
    var serial = "TEST"
    var stringValue = "x"
    var refusedCodes: Set<UInt32> = []

    func scan() -> (requests: [NikonCapabilityScanner.Request], report: NikonCapabilityScanReport) {
        var scanner = NikonCapabilityScanner(isRecording: false)
        var requests: [NikonCapabilityScanner.Request] = []
        while let request = scanner.nextRequest(now: 0) {
            requests.append(request)
            scanner.record(answer(request))
        }
        return (requests, scanner.report)
    }

    func answer(_ request: NikonCapabilityScanner.Request) -> NikonCapabilityScanner.Answer {
        switch request.operation {
        case .getDeviceInfo:
            return .answered(.ok, deviceInfo())
        case .getVendorCodes:
            let codes = request.parameters == [0x09] ? vendorOperations : vendorProperties
            return .answered(.ok, Data(codes.reduce(ByteCoding.uint32LE(UInt32(codes.count))) {
                $0 + ByteCoding.uint32LE($1)
            }))
        case .getVendorPropCodes:
            return .answered(.ok, Data(vendorProperties.reduce(
                ByteCoding.uint32LE(UInt32(vendorProperties.count))) {
                    $0 + ByteCoding.uint16LE(UInt16($1))
                }))
        case .getLiveViewCompressedSize:
            return .answered(.ok, Data(ByteCoding.uint32LE(0x0002_0000)))
        case .getDevicePropDesc, .getDevicePropDescEx:
            let code = request.parameters[0]
            if refusedCodes.contains(code) { return .answered(.unknown, Data()) }
            if code == 0x5011 {
                return .answered(.ok, Self.stringDescriptor(code: code, value: stringValue))
            }
            var bytes =
                request.operation == .getDevicePropDescEx
                ? ByteCoding.uint32LE(code) : ByteCoding.uint16LE(UInt16(code))
            bytes += ByteCoding.uint16LE(0x0002) + [0x01, 0x00, 0x01, 0x00]
            return .answered(.ok, Data(bytes))
        default:
            return .answered(.unknown, Data())
        }
    }

    static func stringDescriptor(code: UInt32, value: String) -> Data {
        var bytes = ByteCoding.uint16LE(UInt16(code)) + ByteCoding.uint16LE(0xFFFF) + [0x01]
        bytes += string("") + string(value) + [0x00]
        return Data(bytes)
    }

    private static func string(_ value: String) -> [UInt8] {
        guard !value.isEmpty else { return [0] }
        var bytes = [UInt8(value.utf16.count + 1)]
        for unit in value.utf16 { bytes += ByteCoding.uint16LE(unit) }
        return bytes + [0, 0]
    }

    private func deviceInfo() -> Data {
        var bytes: [UInt8] = [100, 0] + ByteCoding.uint32LE(10) + [100, 0]
        bytes += [0, 0, 0]  // Empty vendor extension string and functional mode.
        bytes += ByteCoding.uint32LE(UInt32(operations.count))
        for operation in operations { bytes += ByteCoding.uint16LE(operation) }
        bytes += ByteCoding.uint32LE(0)  // Events.
        bytes += ByteCoding.uint32LE(UInt32(properties.count))
        for property in properties { bytes += ByteCoding.uint16LE(property) }
        bytes += ByteCoding.uint32LE(0) + ByteCoding.uint32LE(0)  // Capture and image formats.
        for value in ["Nikon", "ZR", "1.10", serial] { bytes += Self.string(value) }
        return Data(bytes)
    }
}
