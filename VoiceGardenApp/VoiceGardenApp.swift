import SwiftUI

@main
struct VoiceGardenApp: App {
    @StateObject private var store = VoiceEngineStore()
    @State private var tab = "Engines"
    @State private var catalogEngine = ""
    @State private var catalogVisit = UUID()

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                VoiceEnginesView { engine in
                    catalogEngine = engine
                    catalogVisit = UUID()
                    tab = "Store"
                }.tabItem { Label("Voice Engines", systemImage: "switch.2") }.tag("Engines")
                VoiceCatalogView(engineFilter: $catalogEngine).id(catalogVisit)
                    .tabItem { Label("Voice Store", systemImage: "arrow.down.circle") }.tag("Store")
                PlaygroundView().tabItem { Label("Playground", systemImage: "waveform") }.tag("Playground")
                VoiceCloningView().tabItem { Label("Cloning", systemImage: "person.wave.2") }.tag("Cloning")
            }
            .frame(minWidth: 720, minHeight: 510)
            .environmentObject(store)
            .task { await store.reloadModels() }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 960, height: 620)
    }
}
