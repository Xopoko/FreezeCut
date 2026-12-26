// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "FreezeCut",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "FreezeCut"),
        .testTarget(name: "FreezeCutTests", dependencies: ["FreezeCut"])
    ],
    swiftLanguageModes: [.v6]
)
