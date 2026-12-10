import SwiftUI

@main
struct MacBoxApp: App {
    @StateObject private var store = SandboxStore()
    @StateObject private var ui = UIState()

    var body: some Scene {
        WindowGroup("MacBox") {
            ContentView()
                .environmentObject(store)
                .environmentObject(ui)
                .frame(minWidth: 980, minHeight: 640)
        }
    }
}
