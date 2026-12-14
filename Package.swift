// swift-tools-version:6.0
import PackageDescription
let package = Package(
    name: "Goatling",
    platforms: [.macOS(.v15)],
    products: [.library(name: "GoatlingCore", targets: ["GoatlingCore"]), .executable(name: "Goatling", targets: ["Goatling"])],
    targets: [
        .target(name: "GoatlingCore"),
        .executableTarget(name: "Goatling", dependencies: ["GoatlingCore"]),
        .testTarget(name: "GoatlingCoreTests", dependencies: ["GoatlingCore"])
    ],
    swiftLanguageModes: [.v6]
)
