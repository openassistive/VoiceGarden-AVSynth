// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoiceGarden-AVSynth",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "VoiceGarden",
            targets: ["VoiceGardenApp"]
        ),
        .library(
            name: "VoiceGardenAudioUnit",
            targets: ["VoiceGardenAudioUnit"]
        ),
        .library(
            name: "VoiceGardenBridge",
            targets: ["VoiceGardenBridge"]
        )
    ],
    targets: [
        .target(
            name: "VoiceGardenBridgeC",
            path: "VoiceGardenBridge/Sources/VoiceGardenBridgeC",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VoiceGardenBridge",
            dependencies: ["VoiceGardenBridgeC"],
            path: "VoiceGardenBridge/Sources/VoiceGardenBridge",
            linkerSettings: [
                .unsafeFlags([
                    "-L/Users/willwade/GitHub/VoiceGarden/floravox/target/release",
                    "-L/Users/willwade/GitHub/VoiceGarden/floravox/target/debug",
                    "-lfloravox_capi"
                ]),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "VoiceGardenAudioUnit",
            dependencies: ["VoiceGardenBridge"],
            path: "VoiceGardenAudioUnit"
        ),
        .executableTarget(
            name: "VoiceGardenApp",
            dependencies: ["VoiceGardenBridge", "VoiceGardenAudioUnit"],
            path: "VoiceGardenApp"
        ),
        .testTarget(
            name: "VoiceGardenBridgeTests",
            dependencies: ["VoiceGardenBridge"],
            path: "VoiceGardenBridge/Tests/VoiceGardenBridgeTests"
        )
    ]
)
