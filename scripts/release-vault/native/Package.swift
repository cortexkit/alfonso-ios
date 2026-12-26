// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UploaderEnrollment",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UploaderEnrollment", targets: ["UploaderEnrollment"]),
        .executable(name: "uploader-enrollment", targets: ["EnrollmentCLI"]),
    ],
    dependencies: [
        .package(path: "../../../../subconscious/clients/subc-client-swift"),
    ],
    targets: [
        .executableTarget(name: "EnrollmentCLI", dependencies: [
            "UploaderEnrollment", .product(name: "SubcClient", package: "subc-client-swift"),
        ]),
        .testTarget(name: "EnrollmentCLITests", dependencies: [
            "EnrollmentCLI", "UploaderEnrollment", .product(name: "SubcClient", package: "subc-client-swift"),
        ], exclude: ["Fixtures"]),
        .target(
            name: "UploaderEnrollment",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .testTarget(
            name: "UploaderEnrollmentTests",
            dependencies: ["UploaderEnrollment"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
