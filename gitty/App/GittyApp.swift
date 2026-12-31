import SwiftUI

@main
struct GittyApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CodeTextStyle.registerBundledFonts()  // JetBrains Mono, for the code font option
        _ = NetworkCost.shared  // watching the network from the start, so it's known when asked
        CloudSync.start()
    }

    var body: some Scene {
        WindowGroup {
            BrowserView()  // has its own NavigationStack (project folders, symbol pages)
                // Saved before the app may be closed.
                .onChange(of: scenePhase) { _, phase in
                    if phase != .inactive { Usage.shared.setOnScreen(phase == .active) }
                    if phase == .background { Task { await ProjectSymbolIndex.shared.saveIndex() } }
                }
        }
    }
}
