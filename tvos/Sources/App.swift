import SwiftUI
import UIKit
import TVServices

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
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    // Górna półka pyta aplikację o listę zaraz po wyjściu na ekran główny – przez chwilę zostajemy aktywni, żeby odpowiedzieć.
                    var id = UIBackgroundTaskIdentifier.invalid
                    id = UIApplication.shared.beginBackgroundTask(withName: "polka") { UIApplication.shared.endBackgroundTask(id); id = .invalid }
                    TVTopShelfContentProvider.topShelfContentDidChange()
                    dlog("aplikacja", "wyjście na ekran główny")
                    Log.shared.flush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
                }
                .preferredColorScheme(.dark)
                .tint(accent)
        }
    }
}
