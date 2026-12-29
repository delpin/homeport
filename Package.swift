// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Servers",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ServersCore"),
        .executableTarget(name: "Servers", dependencies: ["ServersCore"]),
        .testTarget(name: "ServersCoreTests", dependencies: ["ServersCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
