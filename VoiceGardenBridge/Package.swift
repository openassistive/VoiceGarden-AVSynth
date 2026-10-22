// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoiceGardenBridge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "VoiceGardenBridge",
            targets: ["VoiceGardenBridge"]
        )
    ],
    targets: [
        .target(
            name: "VoiceGardenBridgeC",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VoiceGardenBridge",
            dependencies: ["VoiceGardenBridgeC"],
            linkerSettings: [
                .unsafeFlags([
                    "-L/Users/willwade/GitHub/AACTools/VoiceGarden/floravox/target/release",
                    "-L/Users/willwade/GitHub/AACTools/VoiceGarden/floravox/target/debug",
                    "-Xlinker", "-rpath", "-Xlinker", "/Users/willwade/GitHub/AACTools/VoiceGarden/floravox/target/release",
                    "-lfloravox_capi"
                ]),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "VoiceGardenBridgeTests",
            dependencies: ["VoiceGardenBridge"]
        )
    ]
)
