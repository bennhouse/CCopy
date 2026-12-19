// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CCopy",
    platforms: [.macOS(.v15)],
    targets: [
        // Copy, verify, list. No UI. The source is only opened for reading, except for compacting Git histories.
        .target(name: "CCopyCore", path: "Sources/CCopyCore"),
        // Engine tests on throwaway folders: swift run -c release ccopytest
        .executableTarget(name: "ccopytest", dependencies: ["CCopyCore"], path: "Sources/ccopytest"),
        .executableTarget(name: "CCopyApp", dependencies: ["CCopyCore"], path: "Sources/CCopyApp"),
    ],
    swiftLanguageModes: [.v5]
)
