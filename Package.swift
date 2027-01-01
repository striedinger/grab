// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Grab",
    platforms: [.macOS(.v26), .iOS("27.0")],
    products: [.library(name: "GrabCore", targets: ["GrabCore"])],
    targets: [
        .target(name: "GrabCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Grab", dependencies: ["GrabCore"], swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Osize"], .when(configuration: .release))]),
        .testTarget(name: "GrabCoreTests", dependencies: ["GrabCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
