import SwiftUI

@main
struct VoiceGardenApp: App {
    @StateObject private var store = VoiceEngineStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                VoiceCatalogView().tabItem { Label("Voice Store", systemImage: "arrow.down.circle") }
                PlaygroundView().tabItem { Label("Playground", systemImage: "waveform") }
                VoiceEnginesView().tabItem { Label("Voice Engines", systemImage: "switch.2") }
                VoiceCloningView().tabItem { Label("Cloning", systemImage: "person.wave.2") }
            }
            .frame(minWidth: 720, minHeight: 510)
            .environmentObject(store)
            .task { await store.reloadModels() }
        }
        .windowStyle(.titleBar)
    }
}
