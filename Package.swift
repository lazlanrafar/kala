// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Goenting",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Goenting", resources: [.copy("Fonts")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "GoentingTests", dependencies: ["Goenting"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
