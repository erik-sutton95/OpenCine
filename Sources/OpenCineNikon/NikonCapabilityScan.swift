import Foundation

/// A read-only capability scan of the connected camera, for support: what the body says it can
/// do, in its own words. DeviceInfo, the vendor operation and property lists, one descriptor per
/// property, and the largest live-view frame for the current settings.
///
/// Both sessions drive the same ``NikonCapabilityScanner``; only the transaction call differs.
/// Nothing is written to the camera. The scan never runs while recording: the spec allows these
/// reads during a take, but the descriptors cost one round trip each on the link the take's
/// monitor rides, and recording narrows several enums, so a scan taken then would mislead.
///
/// Privacy: the report carries the model and firmware version, operation and property codes, and
/// integer values only. Serial numbers, strings and arrays (owner, copyright, network names) are
/// never read out; a string property shows its type alone.
public enum NikonCapabilityScan {
    /// The most property descriptors one scan reads.
    public static let descriptorReadLimit = 640
    /// The longest one scan spends on descriptors before it stops and says so.
    public static let descriptorTimeBudgetSeconds: Double = 20
    /// GetVendorCodes parameter for the vendor operation list (the property list is 0x0D).
    public static let vendorOperationListParameter: UInt32 = 0x09
    /// Enum values listed per descriptor; longer enums print a count of the rest.
    public static let listedEnumValues = 64

    /// Why a scan stopped short, or did not run.
    public enum Stop: String, Equatable, Sendable {
        /// The operator was recording; nothing was read.
        case recording
        /// The camera refused DeviceInfo.
        case deviceInfoRefused
        /// The link stopped answering mid-scan.
        case linkLost
        /// The descriptor time budget ran out.
        case timeBudget
        /// The descriptor read limit was reached.
        case readLimit
    }
}

/// What one scan found. `rendered` is the text a diagnostics export carries.
public struct NikonCapabilityScanReport: Equatable, Sendable {
    public var model: String?
    public var deviceVersion: String?
    public var operations: [UInt16] = []
    public var standardProperties: [UInt16] = []
    /// Whether DeviceInfo lists the MTP object operations (0x9801 to 0x9805): the body
    /// answers an MTP host differently from a plain PTP one.
    public var listsMTPOperations = false
    public var vendorOperations: [UInt32]?
    public var vendorProperties: [UInt32]?
    public var liveViewCompressedSize: UInt32?
    public var descriptors: [NikonCapabilityScanDescriptor] = []
    /// Codes whose descriptor read the camera refused, with its answer.
    public var refusals: [UInt32: PTPResponseCode] = [:]
    /// Codes the scan meant to read and did not reach.
    public var unread = 0
    public var stop: NikonCapabilityScan.Stop?

    public init() {}

    public var rendered: String {
        var lines = ["OpenCine Nikon capability scan v1"]
        if let stop { lines.append("stop=\(stop.rawValue)") }
        if model != nil || deviceVersion != nil {
            lines.append("model=\(model ?? "unknown") version=\(deviceVersion ?? "unknown")")
            lines.append("mtpOperations=\(listsMTPOperations ? "listed" : "absent")")
            lines.append(Self.list("operations", operations.map(UInt32.init)))
            lines.append(Self.list("standardProperties", standardProperties.map(UInt32.init)))
        }
        if let vendorOperations { lines.append(Self.list("vendorOperations", vendorOperations)) }
        if let vendorProperties { lines.append(Self.list("vendorProperties", vendorProperties)) }
        if let liveViewCompressedSize {
            lines.append("liveViewCompressedSize=\(liveViewCompressedSize)")
        }
        if !descriptors.isEmpty || !refusals.isEmpty || unread > 0 {
            lines.append(
                "descriptors=\(descriptors.count) refused=\(refusals.count) unread=\(unread)")
        }
        lines += descriptors.map(\.rendered)
        lines += refusals.keys.sorted().map { code in
            "\(Self.hex(code)) refused=\(Self.hex(UInt32(refusals[code]?.rawValue ?? 0), width: 4))"
        }
        return lines.joined(separator: "\n")
    }

    static func list(_ name: String, _ codes: [UInt32]) -> String {
        "\(name)(\(codes.count)): " + codes.map { hex($0, width: 4) }.joined(separator: " ")
    }

    static func hex(_ value: UInt32, width: Int = 4) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return "0x" + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

/// One property descriptor as the scan prints it: type, GetSet, form and the current value, for
/// integer types only.
public struct NikonCapabilityScanDescriptor: Equatable, Sendable {
    public enum Form: Equatable, Sendable {
        case none
        /// Integer range, as little-endian value bytes.
        case range(minimum: [UInt8], maximum: [UInt8], step: [UInt8])
        /// Enumeration: integer values (empty for strings and arrays) and the declared count.
        case enumeration(values: [[UInt8]], count: Int)
    }

    public let code: UInt32
    public let dataType: UInt16
    public let writable: Bool
    /// Current value bytes for an integer type; `nil` for strings and arrays, never read out.
    public let current: [UInt8]?
    public let form: Form

    /// Parses a GetDevicePropDesc (2-byte code) or GetDevicePropDescEx (4-byte code) dataset.
    /// The other code width is tried too, as ``NikonScalarPropertyDescriptor`` does: a body may
    /// answer either. `nil` when the dataset does not hold together or names another property.
    public static func parse(_ data: Data, code: UInt32, extended: Bool) -> Self? {
        let widths = extended ? [4, 2] : [2, 4]
        for width in widths where width == 4 || code <= UInt32(UInt16.max) {
            if let descriptor = parse([UInt8](data), code: code, codeWidth: width) {
                return descriptor
            }
        }
        return nil
    }

    private static func parse(_ bytes: [UInt8], code: UInt32, codeWidth: Int) -> Self? {
        var reader = Reader(bytes: bytes)
        guard let reportedCode = codeWidth == 4 ? reader.uint32() : reader.uint16().map(UInt32.init),
            reportedCode == code, let type = reader.uint16(), let getSet = reader.uint8(),
            getSet <= 1, reader.skipValue(type) != nil, let current = reader.value(type),
            let flag = reader.uint8()
        else { return nil }
        let form: Form
        switch flag {
        case 0:
            form = .none
        case 1:
            guard let minimum = reader.value(type), let maximum = reader.value(type),
                let step = reader.value(type)
            else { return nil }
            form = .range(minimum: minimum ?? [], maximum: maximum ?? [], step: step ?? [])
        case 2:
            guard let count = reader.uint16() else { return nil }
            var values: [[UInt8]] = []
            for _ in 0..<count {
                guard let value = reader.value(type) else { return nil }
                if let value, values.count < NikonCapabilityScan.listedEnumValues {
                    values.append(value)
                }
            }
            form = .enumeration(values: values, count: Int(count))
        default:
            return nil
        }
        guard reader.isAtEnd else { return nil }
        return Self(code: code, dataType: type, writable: getSet == 1, current: current, form: form)
    }

    public var rendered: String {
        var fields = [
            NikonCapabilityScanReport.hex(code), Self.typeName(dataType), writable ? "rw" : "ro",
        ]
        switch form {
        case .none:
            fields.append("none")
        case .range(let minimum, let maximum, let step):
            fields.append("range=\(Self.hex(minimum))..\(Self.hex(maximum))/\(Self.hex(step))")
        case .enumeration(let values, let count):
            let shown = values.map(Self.hex).joined(separator: ",")
            let rest = count > values.count && !values.isEmpty ? ",+\(count - values.count)" : ""
            fields.append("enum[\(count)]" + (values.isEmpty ? "" : "{\(shown)\(rest)}"))
        }
        if let current { fields.append("cur=\(Self.hex(current))") }
        if let property = PTPPropertyCode(rawValue: code) { fields.append("(\(property))") }
        return fields.joined(separator: " ")
    }

    /// Integer types print as hex; array (0x4xxx) and string (0xFFFF) types by name only.
    static func typeName(_ type: UInt16) -> String {
        let scalars = ["i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "i128", "u128"]
        if (1...10).contains(type) { return scalars[Int(type) - 1] }
        if (0x4001...0x400A).contains(type) { return "a" + scalars[Int(type - 0x4000) - 1] }
        if type == 0xFFFF { return "str" }
        return NikonCapabilityScanReport.hex(UInt32(type))
    }

    /// Little-endian bytes as one hex number.
    static func hex(_ bytes: [UInt8]) -> String {
        "0x" + bytes.reversed().map { String(format: "%02X", $0) }.joined()
    }

    /// Bounds-checked little-endian reader over one dataset.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        var isAtEnd: Bool { offset == bytes.count }

        mutating func take(_ count: Int) -> [UInt8]? {
            guard count >= 0, offset + count <= bytes.count else { return nil }
            defer { offset += count }
            return Array(bytes[offset..<(offset + count)])
        }
        mutating func uint8() -> UInt8? { take(1)?.first }
        mutating func uint16() -> UInt16? {
            take(2).map { UInt16($0[0]) | UInt16($0[1]) << 8 }
        }
        mutating func uint32() -> UInt32? {
            take(4).map { $0.enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        }

        /// One value of `type`: integer bytes, or `.some(nil)` for a string or array, which is
        /// stepped over and never kept. `nil` when the dataset is short or the type unknown.
        mutating func value(_ type: UInt16) -> [UInt8]?? {
            if let width = Self.width(type) { return take(width).map { .some($0) } }
            if type == 0xFFFF {
                guard let characters = uint8(), take(Int(characters) * 2) != nil else { return nil }
                return .some(nil)
            }
            if (0x4001...0x400A).contains(type), let width = Self.width(type - 0x4000) {
                guard let count = uint32(), count <= 0x10000,
                    take(Int(count) * width) != nil
                else { return nil }
                return .some(nil)
            }
            return nil
        }

        mutating func skipValue(_ type: UInt16) -> Void? {
            value(type).map { _ in () }
        }

        static func width(_ type: UInt16) -> Int? {
            switch type {
            case 1, 2: 1
            case 3, 4: 2
            case 5, 6: 4
            case 7, 8: 8
            case 9, 10: 16
            default: nil
            }
        }
    }
}

/// The scan as a sequence of reads. A session asks for the next request, runs it, and hands the
/// answer back, until there is none left; then ``report`` holds the result.
///
/// Order: DeviceInfo, the vendor lists, the largest live-view frame, then one descriptor per
/// property (standard codes first), so the time budget only ever cuts descriptors.
public struct NikonCapabilityScanner: Sendable {
    public struct Request: Equatable, Sendable {
        public let operation: PTPOperationCode
        public let parameters: [UInt32]
    }

    /// What a request got: the camera's answer, or nothing because the link failed.
    public enum Answer: Equatable, Sendable {
        case answered(PTPResponseCode, Data)
        case linkFailed
    }

    private enum Step: Equatable, Sendable {
        case deviceInfo, vendorOperations, vendorProperties, legacyVendorProperties
        case compressedSize, descriptor(Int), done
    }

    public private(set) var report = NikonCapabilityScanReport()
    private var step: Step
    private var operations: Set<UInt16> = []
    private var codes: [UInt32] = []
    private var descriptorsStartedAt: Double?

    /// A scan asked for while recording ends at once with ``NikonCapabilityScan/Stop/recording``.
    public init(isRecording: Bool) {
        if isRecording {
            report.stop = .recording
            step = .done
        } else {
            step = .deviceInfo
        }
    }

    /// The next read, or `nil` when the scan is over. `now` is a monotonic clock in seconds.
    public mutating func nextRequest(now: Double) -> Request? {
        switch step {
        case .deviceInfo:
            return Request(operation: .getDeviceInfo, parameters: [])
        case .vendorOperations:
            return Request(
                operation: .getVendorCodes,
                parameters: [NikonCapabilityScan.vendorOperationListParameter])
        case .vendorProperties:
            return Request(
                operation: .getVendorCodes,
                parameters: [ZCameraOperationPolicy.vendorCodesPropertyListParameter])
        case .legacyVendorProperties:
            return Request(operation: .getVendorPropCodes, parameters: [])
        case .compressedSize:
            return Request(operation: .getLiveViewCompressedSize, parameters: [])
        case .descriptor(let index):
            let started = descriptorsStartedAt ?? now
            descriptorsStartedAt = started
            if index >= NikonCapabilityScan.descriptorReadLimit {
                return finish(stop: .readLimit, unreadFrom: index)
            }
            if now - started > NikonCapabilityScan.descriptorTimeBudgetSeconds {
                return finish(stop: .timeBudget, unreadFrom: index)
            }
            let code = codes[index]
            return code <= UInt32(UInt16.max)
                ? Request(operation: .getDevicePropDesc, parameters: [code])
                : Request(operation: .getDevicePropDescEx, parameters: [code])
        case .done:
            return nil
        }
    }

    /// Folds in the answer to the request ``nextRequest(now:)`` last returned.
    public mutating func record(_ answer: Answer) {
        guard case .answered(let code, let data) = answer else {
            if case .descriptor(let index) = step { report.unread = codes.count - index }
            report.stop = .linkLost
            step = .done
            return
        }
        switch step {
        case .deviceInfo:
            guard code == .ok, let info = try? PTPDeviceInfo(data: data) else {
                report.stop = .deviceInfoRefused
                step = .done
                return
            }
            operations = info.operationsSupported
            report.model = Self.safe(info.model)
            report.deviceVersion = Self.safe(info.deviceVersion)
            report.operations = info.operationsSupported.sorted()
            report.standardProperties = info.propertiesSupported.sorted()
            report.listsMTPOperations = (0x9801...0x9805).contains { info.operationsSupported.contains($0) }
            step =
                supports(.getVendorCodes)
                ? .vendorOperations
                : supports(.getVendorPropCodes) ? .legacyVendorProperties : afterVendorLists()
        case .vendorOperations:
            if code == .ok { report.vendorOperations = Self.codes(data, fourByteCodes: true) }
            step = .vendorProperties
        case .vendorProperties, .legacyVendorProperties:
            if code == .ok {
                report.vendorProperties = Self.codes(
                    data, fourByteCodes: step == .vendorProperties)
            }
            step = afterVendorLists()
        case .compressedSize:
            if code == .ok, data.count == 4 {
                report.liveViewCompressedSize = ByteCoding.readUInt32LE([UInt8](data), at: 0)
            }
            step = firstDescriptor()
        case .descriptor(let index):
            let property = codes[index]
            if code != .ok {
                report.refusals[property] = code
            } else if let descriptor = NikonCapabilityScanDescriptor.parse(
                data, code: property, extended: property > UInt32(UInt16.max))
            {
                report.descriptors.append(descriptor)
            } else {
                report.refusals[property] = .unknown
            }
            step = index + 1 < codes.count ? .descriptor(index + 1) : .done
        case .done:
            break
        }
    }

    private mutating func afterVendorLists() -> Step {
        supports(.getLiveViewCompressedSize) ? .compressedSize : firstDescriptor()
    }

    private mutating func prepareCodes() {
        let standard = report.standardProperties.map(UInt32.init).filter { _ in
            supports(.getDevicePropDesc)
        }
        let vendor = (report.vendorProperties ?? []).filter {
            $0 <= UInt32(UInt16.max) ? supports(.getDevicePropDesc) : supports(.getDevicePropDescEx)
        }
        var seen = Set<UInt32>()
        codes = (standard + vendor).filter { seen.insert($0).inserted }
    }

    private mutating func firstDescriptor() -> Step {
        prepareCodes()
        return codes.isEmpty ? .done : .descriptor(0)
    }

    private mutating func finish(stop: NikonCapabilityScan.Stop, unreadFrom index: Int) -> Request? {
        report.stop = stop
        report.unread = codes.count - index
        step = .done
        return nil
    }

    private func supports(_ operation: PTPOperationCode) -> Bool {
        operations.contains(operation.rawValue)
    }

    /// Vendor list in camera order, deduplicated.
    private static func codes(_ data: Data, fourByteCodes: Bool) -> [UInt32] {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return [] }
        let width = fourByteCodes ? 4 : 2
        let count = min(Int(ByteCoding.readUInt32LE(bytes, at: 0)), (bytes.count - 4) / width)
        var seen = Set<UInt32>()
        return (0..<count).compactMap { index in
            let offset = 4 + index * width
            let code =
                fourByteCodes
                ? ByteCoding.readUInt32LE(bytes, at: offset)
                : UInt32(ByteCoding.readUInt16LE(bytes, at: offset))
            return seen.insert(code).inserted ? code : nil
        }
    }

    /// Model and version text from the body, reduced to a plain bounded token.
    private static func safe(_ text: String) -> String {
        let kept = text.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || " ._-".unicodeScalars.contains($0)
        }
        let token = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? "unknown" : String(token.prefix(32))
    }
}
