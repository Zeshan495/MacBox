import SwiftUI

@main
struct MacBoxApp: App {
    @StateObject private var store = SandboxStore()

    var body: some Scene {
        WindowGroup("MacBox") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 980, minHeight: 640)
        }
    }
}
