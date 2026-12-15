import SwiftUI

@main
struct CalorieToolApp: App {
    @State private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .task { await store.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await store.appBecameActive() }
                    }
                }
        }
    }
}
