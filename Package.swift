// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SoundMixer",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SoundMixer",
            path: "Sources/SoundMixer",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
