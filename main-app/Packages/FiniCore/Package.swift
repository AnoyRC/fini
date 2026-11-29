// swift-tools-version: 6.0
import PackageDescription

// FiniCore holds every money calculation as pure Swift value types, with no
// SwiftUI or SwiftData. The app maps its stored models into these types, and
// the server can mirror the same rules later.
let package = Package(
    name: "FiniCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FiniCore", targets: ["FiniCore"])
    ],
    targets: [
        .target(name: "FiniCore"),
        .testTarget(
            name: "FiniCoreTests",
            dependencies: ["FiniCore"],
            // The sync merge cases, shared with the server's tests.
            resources: [.copy("Fixtures")]
        ),
    ]
)
