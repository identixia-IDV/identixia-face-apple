// swift-tools-version:5.9
import Foundation
import PackageDescription

let version = "2.0.4"
let local = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Binaries/IdentixiaFaceSDK.xcframework")

let sdk: Target = local
    ? .binaryTarget(name: "IdentixiaFaceSDK", path: "Binaries/IdentixiaFaceSDK.xcframework")
    : .binaryTarget(
        name: "IdentixiaFaceSDK",
        url: "https://github.com/identixia-IDV/identixia-face-apple/releases/download/\(version)/IdentixiaFaceSDK-\(version).xcframework.zip",
        checksum: "68c711c66dd7dac42ba5f2b91883802ca16746a2c40e622ba8caeb9dfdac35c3")

let package = Package(
    name: "IdentixiaFace",
    defaultLocalization: "en",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "IdentixiaFaceKit", targets: ["IdentixiaFaceKit"]),
        .library(name: "IdentixiaFaceUI", targets: ["IdentixiaFaceUI"]),
    ],
    targets: [
        sdk,
        .target(name: "IdentixiaFaceKit", dependencies: ["IdentixiaFaceSDK"]),
        .target(name: "IdentixiaFaceUI", dependencies: ["IdentixiaFaceKit"], resources: [.process("Resources")]),
        .testTarget(name: "IdentixiaFaceKitTests", dependencies: ["IdentixiaFaceKit"]),
    ]
)
