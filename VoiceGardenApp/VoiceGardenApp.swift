import SwiftUI
import VoiceGardenBridge

#if os(macOS)
@main
struct VoiceGardenApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 960, height: 620)
        Settings {
            PrivacySettingsView()
        }
    }
}
#else
@main
struct VoiceGardenApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
#endif

/// The window's content: the tabs, the download banner and the quick start.
struct RootView: View {
    @StateObject private var store = VoiceEngineStore()
    @State private var tab = "Engines"
    @State private var catalogEngine = ""
    @State private var catalogVisit = UUID()
    @State private var quickStart = false

    var body: some View {
        tabs
            .environmentObject(store)
            .task { await store.reloadModels() }
            .sheet(isPresented: $quickStart) {
                QuickStartView()
                    .environmentObject(store)
            }
            .onAppear {
                // The quick start is offered until there is a voice and the question
                // about analytics has been answered.
                if Analytics.shouldOfferQuickStart(registeredVoices: store.registrations.count) {
                    quickStart = true
                }
            }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            VoiceEnginesView { engine in
                catalogEngine = engine
                catalogVisit = UUID()
                tab = "Store"
            }.tabItem { Label("Voice Engines", systemImage: "switch.2") }.tag("Engines")
            VoiceCatalogView(engineFilter: $catalogEngine).id(catalogVisit)
                .tabItem { Label("Voice Store", systemImage: "arrow.down.circle") }.tag("Store")
            PlaygroundView().tabItem { Label("Playground", systemImage: "waveform") }.tag("Playground")
            #if os(macOS)
            VoiceCloningView().tabItem { Label("Cloning", systemImage: "person.wave.2") }.tag("Cloning")
            #else
            PrivacySettingsView().tabItem { Label("Privacy", systemImage: "hand.raised") }.tag("Privacy")
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ModelDownloadBanner(progress: store.downloadProgress, cancel: store.cancelInstall)
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 510)
        #endif
    }
}

private struct ModelDownloadBanner: View {
    @ObservedObject var progress: ModelDownloadProgress
    let cancel: () -> Void

    var body: some View {
        if let download = progress.state {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(download.name).fontWeight(.medium).lineLimit(1)
                            if download.sizeMB.isFinite, download.sizeMB > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(download.sizeMB * 1_000_000),
                                                               countStyle: .file))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let fraction = download.fraction {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                                    .monospacedDigit()
                            }
                        }
                        if let fraction = download.fraction {
                            ProgressView(value: fraction).accessibilityLabel("Installation progress")
                        } else {
                            ProgressView().progressViewStyle(.linear).accessibilityLabel("Preparing installation")
                        }
                        Text(download.phase).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Cancel Download", action: cancel)
                        .disabled(!download.canCancel)
                }
                .padding(12)
            }
            .background(.bar)
        }
    }
}
