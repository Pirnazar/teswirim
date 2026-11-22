// swift-tools-version:5.9
// Builds the platform-independent core (models, API clients, feed merging, turbo-stream decoding)
// outside Xcode — used for unit tests and live API checks on Windows/Linux/macOS.
// The iOS app itself is built from Teswirim.xcodeproj, which compiles the same source files.
import PackageDescription

let package = Package(
    name: "TeswirimCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TeswirimCore", targets: ["TeswirimCore"]),
    ],
    targets: [
        .target(
            name: "TeswirimCore",
            path: "Teswirim",
            exclude: ["UI", "App", "Platform", "Resources"],
            sources: ["Core", "API"]
        ),
        .executableTarget(
            name: "LiveCheck",
            dependencies: ["TeswirimCore"],
            path: "Tools/LiveCheck"
        ),
        .testTarget(
            name: "TeswirimCoreTests",
            dependencies: ["TeswirimCore"],
            path: "TeswirimTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
