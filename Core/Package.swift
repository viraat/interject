// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InterjectCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "InterjectCore", targets: ["InterjectCore"])],
    dependencies: [
        // Pinned to the commit that was read and benchmarked. Review the diff before moving it.
        .package(url: "https://github.com/BradleyFarquharson/cohere-metal", revision: "0a2e85f3abf74b46d0f82753abc59349310830d7"),
    ],
    targets: [
        .target(name: "InterjectCore", dependencies: [.product(name: "CohereMetal", package: "cohere-metal")]),
        .executableTarget(name: "replay", dependencies: ["InterjectCore"]),
        .testTarget(name: "InterjectCoreTests", dependencies: ["InterjectCore"]),
    ],
    swiftLanguageModes: [.v5]
)
