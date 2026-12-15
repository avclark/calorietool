import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Group {
            switch store.phase {
            case .loading:
                ProgressView()
            case .needsJoin:
                JoinView()
            case .offline:
                ContentUnavailableView {
                    Label("Can't connect", systemImage: "wifi.slash")
                } description: {
                    Text("The food log needs a connection to load.")
                } actions: {
                    Button("Try Again") { Task { await store.start() } }
                }
            case .ready:
                NavigationStack {
                    DayView(day: nil)
                }
            }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}
