// swift-tools-version:5.9
import Foundation
import PackageDescription

let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".native/lib").path

let package = Package(
    name: "VoiceGardenBridge",
    platforms: [.macOS(.v14)],
    products: [.library(name: "VoiceGardenBridge", targets: ["VoiceGardenBridge"])],
    targets: [
        .target(name: "VoiceGardenBridgeC", publicHeadersPath: "include"),
        .target(
            name: "VoiceGardenBridge",
            dependencies: ["VoiceGardenBridgeC"],
            linkerSettings: [
                .unsafeFlags(["-L", native]),
                .linkedLibrary("voicegarden_native"),
                .linkedLibrary("qwen3tts"),
                .linkedLibrary("omnivoice"),
                .linkedLibrary("c++"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration")
            ]
        )
    ]
)
