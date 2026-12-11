import Foundation
import OpenCineCore

/// The shared screen's rules over the coordinator: what the Add list offers, the close copy, the
/// Auto LUT toggles, the stage tiles with the app's readings and the tools the app supports. Each
/// follows a capability (the commissioner's presence, the camera policy, the host's values), never
/// a brand. Kotlin twin: `MultiviewCoordinatorScreen.kt`.
@available(macOS 14, *)
extension MultiviewCoordinator {
    /// `slot`'s camera name, nil while the slot is empty.
    public func cameraName(slot: Int) -> String? {
        members[slot].camera.map { describe($0).name }
    }

    /// Found cameras the Add list offers: those the policy lets join (experimentally if need be
    /// and the commissioner offers it) and that are not members. One without a picture says so
    /// and joins experimentally where it can.
    public func pickerRows() -> [MultiviewPickerRow] {
        addable.map { camera in
            let record = describe(camera)
            let preview = policy.hasPreview(camera)
            return MultiviewPickerRow(
                id: record.id.uuidString, title: record.name,
                detail: preview || !offersExperimentalJoin ? nil : MultiviewCopy.previewUnavailable,
                limited: !preview)
        }
    }

    /// The Add list's footer for this stage's network.
    public var pickerFooter: String {
        let footer = MultiviewCopy.pickerFooter(
            network: ssid, commissioned: commissioner != nil,
            asksApproval: commissioner?.asksApprovalOnCamera ?? false)
        guard let guidance = host?.pickerGuidance, !guidance.isEmpty else { return footer }
        return footer + "\n\n" + guidance
    }

    /// Adds the camera of the Add list's row `id` to `slot` (experimentally when it shows no
    /// picture and the commissioner offers it); false when the row is gone.
    @discardableResult public func enqueueAdd(pickerRow id: String, slot: Int) -> Bool {
        guard let camera = addable.first(where: { describe($0).id.uuidString == id }) else {
            return false
        }
        enqueueAdd(
            camera, slot: slot, experimental: offersExperimentalJoin && !policy.hasPreview(camera))
        return true
    }

    var addable: [Camera] {
        let members = Set(members.compactMap { $0.camera.map { describe($0).id } })
        let experimental = offersExperimentalJoin
        return found.filter { camera in
            if case .refused = policy.qualification(camera, experimental: experimental) {
                return false
            }
            return !members.contains(describe(camera).id)
        }
    }

    /// The stage asks the operator for its shared network with the network wizard (and offers
    /// the Shared Wi-Fi button): only where a commissioner moves cameras onto it. Without one the
    /// cameras already share this phone's network.
    public var choosesNetwork: Bool { commissioner != nil }

    /// The experimental shared Wi-Fi path: a failed camera may try it and a camera without a
    /// picture joins through it, only where the commissioner offers it.
    public var offersExperimentalJoin: Bool { commissioner?.joinsExperimentally ?? false }

    /// What the shared screen does when it appears: starts the stage (unless `startsSession` is
    /// false, a review fixture) and answers whether the network wizard opens first. Both screens
    /// call it, so an app presents the screen over a coordinator it has not started.
    @discardableResult public func screenAppeared(startsSession: Bool) -> Bool {
        if startsSession { start() }
        return choosesNetwork && !networkConfigured
    }

    /// Whether closing returns cameras to their own networks: only an app that moved them there.
    public var networkRestore: MultiviewNetworkRestore {
        commissioner == nil ? .none : .cameraNetworks
    }

    /// The network wizard may scan through a nearby camera.
    public var scansNetworks: Bool { commissioner?.scansNetworks ?? false }

    /// Toggles `slot`'s Auto LUT and saves the choice.
    public func toggleLUT(slot: Int) {
        members[slot].lutEnabled.toggle()
        host?.lutChanged(slot: slot)
        persistStage()
    }

    /// The LUT tool: every member on, unless all already are (then every member off).
    public func toggleLUT() {
        let slots = memberSlots
        let enabled = !slots.allSatisfy { members[$0].lutEnabled }
        for slot in slots where members[slot].lutEnabled != enabled {
            members[slot].lutEnabled = enabled
            host?.lutChanged(slot: slot)
        }
        persistStage()
    }

    /// Some member grades its picture.
    public var lutOn: Bool { memberSlots.contains { members[$0].lutEnabled } }

    /// The FALSE tool: false color on every tile, or off, kept for the next stage.
    public func toggleFalseColor() {
        presentation.falseColor.toggle()
        host?.falseColorChanged()
    }

    /// The stage's values for `slot` from the app's readings (or the camera's name alone), nil
    /// while it is empty. The Auto LUT option shows only where the app grades pictures.
    public func stageTile(_ slot: Int) -> MultiviewTile? {
        guard let camera = members[slot].camera else { return nil }
        let readings =
            host?.readings(slot: slot)
            ?? MultiviewTileReadings(
                name: describe(camera).name, hasPicture: members[slot].publishing)
        guard var tile = tile(slot, readings) else { return nil }
        if host?.appliesAutoLUT != true {
            tile.actions.removeAll { $0.id == MultiviewCameraAction.lut }
        }
        return tile
    }

    /// The program camera's readouts (Center stage), nil while its slot is empty or the app reads
    /// nothing from it.
    public var programReadouts: [MultiviewReadout]? {
        guard !members.isEmpty else { return nil }
        let slot = min(members.count - 1, max(0, presentation.selected))
        guard members[slot].camera != nil else { return nil }
        return host?.readings(slot: slot)?.readouts
    }

    /// Slots whose camera settings the popup edits: every member, when the app edits settings.
    public var cameraSettingsSlots: [Int] { host?.editsCameraSettings == true ? memberSlots : [] }

    /// The tools the stage offers: CAMERA where the app edits settings, LUT where it grades,
    /// FALSE where it paints false color, AUDIO where it reads levels and TC where it jams timecode.
    public var toolAvailability: MultiviewToolAvailability {
        MultiviewToolAvailability(
            cameraSettingsSlots: Set(cameraSettingsSlots),
            pictureLUTSlots: host?.appliesAutoLUT == true ? Set(memberSlots) : [],
            falseColorSlots: host?.rendersFalseColor == true ? Set(memberSlots) : [],
            audioSlots: host?.reportsAudioLevels == true ? Set(memberSlots) : [],
            timecodeSlots: host?.timecodeJam != nil ? Set(memberSlots) : [])
    }
}
