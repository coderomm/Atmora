// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Atmora",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Updates (Sparkle, standard user interface).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .executableTarget(
            name: "Atmora",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Atmora",
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("Metal"), .linkedFramework("MetalKit"),
                .linkedFramework("Carbon"), .linkedFramework("ServiceManagement"), .linkedFramework("IOKit"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        )
    ]
)
