#if os(iOS)
import Foundation
import OpenCineCameraControls
import XCTest

final class MonitorMediaSourceCopyTests: XCTestCase {
    private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }

    func testEveryMediaCategoryNamesTheDeviceAndCategoryInTheSelectedLanguage() {
        let devices = [("this iPad", "此 iPad"), ("this iPhone", "此 iPhone"), ("this Mac", "此 Mac")]
        let categories = [("clips", "片段"), ("videos", "视频"), ("photos", "照片"), ("favorites", "收藏的项目")]
        for (device, translatedDevice) in devices {
            for (category, translatedCategory) in categories {
                XCTAssertEqual(MonitorMediaSourceCopy.filesHeldEmptyTitle(device: device, items: category),
                    chinese ? "\(translatedDevice) 上没有\(translatedCategory)" : "No \(category) on \(device)")
            }
        }
    }

    func testHeldCountsKeepTheCameraWiFiAndNetworkRefusalReasonsDistinct() {
        for computer in [false, true] {
            for count in [0, 1, 2] {
                let more: String
                let empty: String
                if chinese {
                    let reason = computer ? "无法通过当前网络读取。" : "请连接相机热点后打开。"
                    more = "另有 \(count) 个片段保存在相机中，" + reason
                    empty = "有 \(count) 个片段保存在相机中，" + reason
                } else if computer {
                    more = "\(count) more \(count == 1 ? "is" : "are") on the camera, which does not share its clips on this network."
                    empty = "\(count) \(count == 1 ? "is" : "are") on the camera, which does not share its clips on this network."
                } else {
                    more = "\(count) more \(count == 1 ? "is" : "are") on the camera and \(count == 1 ? "opens" : "open") on its own Wi-Fi."
                    empty = "\(count) \(count == 1 ? "is" : "are") on the camera and \(count == 1 ? "opens" : "open") on its own Wi-Fi."
                }
                let noCount: String
                if chinese {
                    noCount = computer ? "相机无法通过当前网络提供片段文件。" : "请连接相机热点后打开新拍的片段。"
                } else {
                    noCount = computer ? "This camera does not share its clips on this network." : "New clips open on the camera’s own Wi-Fi."
                }
                let prefix = chinese ? "仅显示保存在此 iPad 上的片段。" : "Only clips on this iPad are shown."
                XCTAssertEqual(MonitorMediaSourceCopy.filesHeldNotice(device: "this iPad", hidden: count, computer: computer),
                    prefix + " " + (count > 0 ? more : noCount))
                XCTAssertEqual(MonitorMediaSourceCopy.filesHeldEmpty(hidden: count, computer: computer), empty)
            }
        }
    }

    func testBlockedClipAndCameraWiFiActionExplainTheConnectionWithoutChangingIt() {
        XCTAssertEqual(MonitorMediaSourceCopy.useCameraWiFi, chinese ? "连接相机热点" : "Use Camera Wi-Fi")
        XCTAssertEqual(MonitorMediaSourceCopy.filesHeldClip(), chinese
            ? "此片段仍保存在相机中，请连接相机热点后播放。"
            : "This clip is still on the camera. It plays on the camera’s own Wi-Fi.")
        XCTAssertEqual(MonitorMediaSourceCopy.filesHeldClip(computer: true), chinese
            ? "此片段仍保存在相机中，无法通过当前网络读取。"
            : "This clip is still on the camera, which does not share its clips on this network.")
    }
}
#endif
