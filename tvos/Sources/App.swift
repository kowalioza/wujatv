import SwiftUI
import UIKit

@main
struct WujaTVApp: App {
    @StateObject private var store = Store.shared

    init() {
        dlog("start", "BynioTV dla Apple TV \(appVersion) (budowanie \(appBuild))")
        Diag.start()
        LocalServer.shared.start()
        ChannelLogos.load()
        Sync.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(IntroOverlay())   // intro tylko przy zimnym starcie; powrót z tła go nie pokazuje
                .environmentObject(store)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    // Wyjście na ekran główny / uśpienie: zamykamy połączenie z dostawcą (limit połączeń konta) i zapamiętujemy, co grało.
                    dlog("aplikacja", "przejście w tło")
                    PlayerModel.shared.appBackground()
                    Diag.markBackground()
                    Log.shared.flush()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    // Powrót: system mógł zabrać gniazdo lokalnego serwera – zawsze otwieramy je od nowa, dopiero potem wznawiamy odtwarzanie.
                    dlog("aplikacja", "powrót z tła")
                    LocalServer.shared.restart("powrót aplikacji z tła")
                    PlayerModel.shared.appForeground()
                    Sync.shared.runNow()
                }
                .preferredColorScheme(.dark)
                .tint(accent)
        }
    }
}
