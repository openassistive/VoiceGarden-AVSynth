import SwiftUI
import AVFoundation

@main
struct VoiceGardenApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.titleBar)
    }
}

struct ContentView: View {
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceCatalogView()
                .tabItem {
                    Label("Voice Store", systemImage: "arrow.down.circle")
                }
                .tag(0)

            PlaygroundView()
                .tabItem {
                    Label("Playground", systemImage: "waveform")
                }
                .tag(1)

            CredentialManagerView()
                .tabItem {
                    Label("Cloud Engines", systemImage: "key.fill")
                }
                .tag(2)
        }
        .frame(minWidth: 700, minHeight: 500)
        .onAppear {
            ExtensionManager.shared.ensureExtensionEnabled()
        }
    }
}
