// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Heliarc",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Heliarc", targets: ["Heliarc"]),
    ],
    targets: [
        .target(
            name: "HeliarcCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Heliarc",
            dependencies: ["HeliarcCore"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-dead_strip"]),
            ]
        ),
        .testTarget(
            name: "HeliarcCoreTests",
            dependencies: ["HeliarcCore"]
        ),
        .testTarget(
            name: "HeliarcUITests",
            dependencies: ["Heliarc", "HeliarcCore"]
        ),
    ]
)
