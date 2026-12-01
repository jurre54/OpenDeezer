// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenDeezerKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "OpenDeezerKit", targets: ["OpenDeezerKit"])],
    targets: [
        .target(name: "OpenDeezerKit"),
        .testTarget(name: "OpenDeezerKitTests", dependencies: ["OpenDeezerKit"])
    ]
)
