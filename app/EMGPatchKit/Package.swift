// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EMGPatchKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "EMGPatchKit", targets: ["EMGPatchKit"])],
    targets: [
        .target(name: "EMGPatchKit"),
        .testTarget(name: "EMGPatchKitTests", dependencies: ["EMGPatchKit"]),
    ]
)
