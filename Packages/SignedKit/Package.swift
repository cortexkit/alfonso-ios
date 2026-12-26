// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SignedKit",
    platforms: [.iOS("26.0")],
    products: [.library(name: "SignedKit", targets: ["SignedKit"])],
    targets: [
        // Built from bridge/ by scripts/build-xcframework.sh. The library is only for iOS, so this package has no
        // tests of its own: bridge/src/tests.rs runs on Linux, and AlfonsoTests/SignedKitParityTests in the app.
        .binaryTarget(name: "SignedCore", path: "SignedCore.xcframework"),
        .target(name: "SignedKit", dependencies: ["SignedCore"]),
    ]
)
