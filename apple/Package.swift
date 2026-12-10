// swift-tools-version:5.9
// AG Horizon's core for iPhone and iPad: everything that isn't a screen (README.md)
import PackageDescription

let package = Package(
    name: "AGHorizonKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "AGHorizonKit", targets: ["AGHorizonKit"]),
    ],
    targets: [
        .target(name: "AGHorizonKit"),
        .testTarget(
            name: "AGHorizonKitTests",
            dependencies: ["AGHorizonKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
