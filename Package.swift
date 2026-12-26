// swift-tools-version:5.9
import Foundation
import PackageDescription

let version = "2.0.0"
let local = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Binaries/IdentixiaFaceSDK.xcframework")

let sdk: Target = local
    ? .binaryTarget(name: "IdentixiaFaceSDK", path: "Binaries/IdentixiaFaceSDK.xcframework")
    : .binaryTarget(
        name: "IdentixiaFaceSDK",
        url: "https://github.com/identixia-IDV/identixia-face-apple/releases/download/\(version)/IdentixiaFaceSDK-\(version).xcframework.zip",
        checksum: "763f35c1b42821a20eef97337b1409dc6318d48a10ad32403267d125328c0d16")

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
