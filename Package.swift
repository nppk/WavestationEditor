// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WavestationEditor",
    platforms: [.macOS(.v13)],
    targets: [
        // SysEx codec, data model and CoreMIDI transport. No UI.
        .target(name: "WavestationKit"),
        // The macOS app.
        .executableTarget(name: "WavestationEditor", dependencies: ["WavestationKit"]),
        // Command-line helper: self-tests, .syx inspection, MIDI port listing.
        .executableTarget(name: "wstool", dependencies: ["WavestationKit"]),
    ]
)
