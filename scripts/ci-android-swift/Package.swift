// swift-tools-version: 6.0
import PackageDescription

// Union of the OpenCine products used by the apps' Android facades and portable cores.
// Keep this consumer separate from the shipping package so SwiftPM builds each module
// once as an app dependency, without pulling in the Apple products or any app checkout.
let products = [
    "MonitorPresentation", "OpenCineCameraVocabulary", "OpenCineCore", "OpenCineMedia",
    "OpenCineMotion", "OpenCineRelay", "OpenCineJNISupport", "OpenCineStreamingAndroid",
    // OpenPocketCine
    "OpenCineDJI", "OpenCineDJIAndroid",
    // OpenInstaCine
    "Insta360Protocol",
    // OpenZCine
    "OpenCineNikon", "OpenCineNikonAndroid", "OpenCineFrameIOAndroid", "OpenCineGyroAndroid",
]

let package = Package(
    name: "AndroidSwiftCheck",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "AndroidSwiftCheck", type: .dynamic, targets: ["AndroidSwiftCheck"]),
    ],
    dependencies: [.package(name: "OpenCine", path: "../..")],
    targets: [
        .target(
            name: "AndroidSwiftCheck",
            dependencies: products.map { .product(name: $0, package: "OpenCine") }
        ),
    ]
)
