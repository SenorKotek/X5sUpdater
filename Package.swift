// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "X5sUpdater", platforms: [.macOS(.v13)],
    products: [.executable(name: "X5sUpdater", targets: ["X5sUpdater"]), .executable(name: "x5s-check", targets: ["X5sCheck"]), .executable(name: "x5s-selftest", targets: ["X5sSelfTest"])],
    targets: [
        .target(name: "CZip", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "X5sCore", dependencies: ["CZip"]),
        .executableTarget(name: "X5sUpdater", dependencies: ["X5sCore"]),
        .executableTarget(name: "X5sCheck", dependencies: ["X5sCore"]),
        .executableTarget(name: "X5sSelfTest", dependencies: ["X5sCore"], path: "Tests/X5sCoreTests", resources: [.copy("Fixtures")])
    ]
)
