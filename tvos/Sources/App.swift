import SwiftUI

@main
struct WujaTVApp: App {
    @StateObject private var store = Store.shared

    init() {
        dlog("start", "WUJA TV dla Apple TV \(appVersion) (budowanie \(appBuild))")
        LocalServer.shared.start()
        let plug = (try? FileManager.default.contentsOfDirectory(atPath: Bundle.main.builtInPlugInsPath ?? "")) ?? []
        dlog("półka", plug.isEmpty ? "rozszerzenie górnej półki NIE jest zainstalowane (program instalujący usunął je z paczki)" : "rozszerzenie górnej półki zainstalowane: \(plug.joined(separator: ", "))")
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
