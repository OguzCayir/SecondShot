// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "SecondShot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CFdPass"),
        .target(name: "SecondShotCore", dependencies: ["CFdPass"], swiftSettings: v5),
        .executableTarget(name: "SecondShot", dependencies: ["SecondShotCore"], swiftSettings: v5),
        .executableTarget(name: "secondshot-cli", dependencies: ["SecondShotCore"], swiftSettings: v5),
        .executableTarget(name: "ThumbHelper", swiftSettings: v5),
        .testTarget(name: "SecondShotCoreTests", dependencies: ["SecondShotCore"], swiftSettings: v5),
    ]
)
