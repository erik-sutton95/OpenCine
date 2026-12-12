import MonitorPresentation
import OpenCineAppKit
import OpenCineCore
import Testing

/// SIMULATED links: the line on the cameras page names what the phone sees (OpenCine #477).
/// Nothing here reads a radio or a cable.
@Suite struct PhoneLinksTests {
    @Test func aCameraOnTheCableAndTheWiFiNameLeadTheLine() {
        let status = PhoneLinks(usbCameras: 1, wiFi: .joined(name: "Set-5G"), cellular: true).status
        #expect(status.text == "USB camera attached · Wi-Fi “Set-5G”")
        #expect(!status.attention)
    }

    @Test func severalCamerasOnCablesAreCounted() {
        let status = PhoneLinks(usbCameras: 2, wiFi: .joined(name: nil)).status
        #expect(status.text == "2 USB cameras attached · On Wi-Fi")
    }

    @Test func aNetworkWithoutAReadableNameIsJustWiFi() {
        #expect(PhoneLinks(wiFi: .joined(name: nil)).status.text == "On Wi-Fi")
        #expect(PhoneLinks(wiFi: .joined(name: " ")).status.text == "On Wi-Fi")
    }

    @Test func cellularOnlyNeedsAttention() {
        let status = PhoneLinks(cellular: true).status
        #expect(status.text == "Cellular only")
        #expect(status.attention)
    }

    @Test func theHotspotIsALinkOfItsOwn() {
        let status = PhoneLinks(hotspotOn: true, cellular: true).status
        #expect(status.text == "Hotspot on")
        #expect(!status.attention)
    }

    @Test func noLinkAtAllSaysNoWiFi() {
        #expect(PhoneLinks().status == CamerasPageStatus(text: "No Wi-Fi", attention: true))
    }

    @Test func aCameraOnTheCableNeedsNoWiFi() {
        #expect(
            PhoneLinks(usbCameras: 1).status
                == CamerasPageStatus(text: "USB camera attached · No Wi-Fi", attention: false))
    }

    @Test func localNetworkOffComesLastAndNeedsAttention() {
        let status = PhoneLinks(wiFi: .joined(name: "Set"), localNetworkOff: true).status
        #expect(status.text == "Wi-Fi “Set” · Local Network off")
        #expect(status.attention)
    }

    @Test func theSpokenLineSaysWhoseLinksTheseAre() {
        let status = PhoneLinks(usbCameras: 1, wiFi: .joined(name: "Set")).status
        #expect(status.spoken == "This phone: USB camera attached, Wi-Fi “Set”")
    }
}

/// SIMULATED routes: badges name the routes from what the phone sees before any prompt, and a
/// camera on the cable opens the guide on USB (OpenCine #477).
@Suite struct RouteBadgesTests {
    @Test func usbIsBestWhateverTheCableShows() {
        for cable in [CableSight.camera, .nothing, .unknown] {
            #expect(RouteBadges.badge(.usb, cable: cable) == "Best")
        }
    }

    @Test func theHotspotIsSuggestedOnlyWhenThePhoneSeesNoCable() {
        #expect(RouteBadges.badge(.phoneHotspot, cable: .nothing) == "Suggested")
        #expect(RouteBadges.badge(.phoneHotspot, cable: .camera) == nil)
        #expect(RouteBadges.badge(.phoneHotspot, cable: .unknown) == nil)
    }

    @Test func otherRoutesCarryNoBadge() {
        for kind in [RouteKind.cameraAccessPoint, .infrastructureNetwork, .captureDevice] {
            for cable in [CableSight.camera, .nothing, .unknown] {
                #expect(RouteBadges.badge(kind, cable: cable) == nil)
            }
        }
    }

    @Test func aCameraOnTheCableOpensTheGuideOnUSB() {
        let kinds: [RouteKind] = [.cameraAccessPoint, .phoneHotspot, .usb]
        #expect(RouteBadges.preselected(kinds, cable: .camera) == .usb)
        #expect(RouteBadges.preselected(kinds, cable: .nothing) == nil)
        // iOS: ImageCaptureCore shows a camera only after its access prompt.
        #expect(RouteBadges.preselected(kinds, cable: .unknown) == nil)
        #expect(RouteBadges.preselected([.cameraAccessPoint], cable: .camera) == nil)
    }

    @Test func theSharedChooserCarriesTheBadges() {
        let routes = [
            StationSetupRoute(.usb), StationSetupRoute(.phoneHotspot),
            StationSetupRoute(.cameraAccessPoint),
        ]
        let seen = StationNetworkSetupRules.setupChooser(
            context: .camera(StationNetworkSetupRulesTests.camera), routes: routes, cable: .nothing)
        #expect(seen.options.map(\.kind) == [.phoneHotspot, .cameraAccessPoint, .usb])
        #expect(seen.options.map(\.badge) == ["Suggested", nil, "Best"])
        let unseen = StationNetworkSetupRules.setupChooser(
            context: .camera(StationNetworkSetupRulesTests.camera), routes: routes)
        #expect(unseen.options.map(\.badge) == [nil, nil, "Best"])
    }
}
