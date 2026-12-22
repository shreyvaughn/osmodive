// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SomkobDrive",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "SomkobDriveCore"),
        .executableTarget(name: "SomkobDrive", dependencies: ["SomkobDriveCore"]),
        .testTarget(name: "SomkobDriveCoreTests", dependencies: ["SomkobDriveCore"]),
    ],
    swiftLanguageModes: [.v5]
)
