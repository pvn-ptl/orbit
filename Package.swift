// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Orbit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Orbit", targets: ["Orbit"]),
    ],
    targets: [
        // File-system logic with no UI: naming rules, listing, sorting, formatting, session state.
        .target(name: "OrbitCore"),
        // The AppKit app.
        .executableTarget(
            name: "Orbit",
            dependencies: ["OrbitCore"],
            linkerSettings: [.linkedFramework("Quartz"), .linkedFramework("QuickLookThumbnailing"), .linkedFramework("MapKit"), .linkedFramework("ImageCaptureCore")]
        ),
        // `swift run OrbitChecks`: the Command Line Tools have neither XCTest nor Swift Testing's macros.
        .executableTarget(name: "OrbitChecks", dependencies: ["OrbitCore"]),
    ],
    swiftLanguageModes: [.v5]
)
