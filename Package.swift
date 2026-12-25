// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "URMix",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "URMix"),
        .testTarget(name: "URMixTests", dependencies: ["URMix"]),
    ]
)
