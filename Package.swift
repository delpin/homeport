// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Homeport",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HomeportCore"),
        .executableTarget(name: "Homeport", dependencies: ["HomeportCore"]),
        .testTarget(name: "HomeportCoreTests", dependencies: ["HomeportCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
