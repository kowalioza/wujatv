import SwiftUI

@main
struct WujaTVApp: App {
    @StateObject private var store = Store.shared

    init() {
        dlog("start", "WUJA TV dla Apple TV \(appVersion) (budowanie \(appBuild))")
        LocalServer.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(accent)
        }
    }
}
