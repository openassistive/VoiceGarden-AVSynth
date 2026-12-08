// swift-tools-version:5.9
import Foundation
import PackageDescription

let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".native/lib").path
let runtimeSearchPath: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", native])]

let package = Package(
    name: "VoiceGarden-AVSynth",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VoiceGarden", targets: ["VoiceGardenApp"]),
        .library(name: "VoiceGardenAudioUnit", targets: ["VoiceGardenAudioUnit"])
    ],
    dependencies: [.package(path: "VoiceGardenBridge")],
    targets: [
        .target(name: "VoiceGardenAudioUnit", dependencies: ["VoiceGardenBridge"],
                path: "VoiceGardenAudioUnit", exclude: ["Info.plist", "VoiceGardenAudioUnit.entitlements"]),
        .executableTarget(name: "VoiceGardenApp", dependencies: ["VoiceGardenBridge"],
                          path: "VoiceGardenApp", exclude: ["Info.plist", "VoiceGardenApp.entitlements", "AppIcon.svg", "Assets.xcassets"],
                          linkerSettings: runtimeSearchPath),
        .testTarget(name: "VoiceGardenBridgeTests",
                    dependencies: ["VoiceGardenBridge", "VoiceGardenAudioUnit"],
                    path: "VoiceGardenBridge/Tests/VoiceGardenBridgeTests",
                    linkerSettings: runtimeSearchPath)
    ]
)
