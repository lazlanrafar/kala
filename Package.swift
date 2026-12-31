// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kala",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Kala", resources: [.copy("Fonts"), .copy("Pictures")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "KalaTests", dependencies: ["Kala"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
