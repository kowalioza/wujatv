import SwiftUI
import AppKit
import Combine
import VLCKit

/// BynioTV na macOS. Silnik (połączenia z dostawcą, bufor, wybór odtwarzacza, zapasowe źródła, raporty) jest wspólny
/// z wersją na Apple TV (tvos/Sources); tutaj jest tylko interfejs pod mysz i klawiaturę.
@main
struct BynioTVMacApp: App {
    @NSApplicationDelegateAdaptor(MacDelegate.self) var delegate
    @StateObject private var store = Store.shared

    var body: some Scene {
        Window("BynioTV", id: "main") {
            MacRoot()
                .modifier(IntroOverlay())
                .environmentObject(store)
                .frame(minWidth: 980, minHeight: 620)
                .preferredColorScheme(.dark)
                .tint(accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
    }
}

final class MacDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        dlog("start", "BynioTV dla macOS \(appVersion) (budowanie \(appBuild))")
        Diag.start()
        LocalServer.shared.start()
        ChannelLogos.load()
        MacUI.shared.start()
        Sync.shared.start()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            // uśpienie komputera: zamykamy połączenie z dostawcą (limit połączeń konta) i zapamiętujemy, co grało
            dlog("aplikacja", "komputer zasypia")
            PlayerModel.shared.appBackground()
            Log.shared.flush()
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            dlog("aplikacja", "komputer obudzony")
            LocalServer.shared.restart("wybudzenie komputera")
            Sync.shared.runNow()
            let full = MacUI.shared.wasFull
            PlayerModel.shared.appForeground()
            if PlayerModel.shared.kind == .live { PlayerModel.shared.fullscreen = full }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        dlog("aplikacja", "zamknięcie aplikacji")
        PlayerModel.shared.stop()
        Diag.markBackground()
        Store.shared.saveRuntime()
        Log.shared.flush()
    }
}

enum MacSection: String, CaseIterable, Identifiable {
    case home, live, events, vod, series, favs, search, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Start"
        case .live: return "Live TV"
        case .events: return "Wydarzenia"
        case .vod: return "Filmy"
        case .series: return "Seriale"
        case .favs: return "Ulubione"
        case .search: return "Szukaj"
        case .settings: return "Ustawienia"
        }
    }
    static let main: [MacSection] = [.home, .live, .events, .vod, .series, .favs]
}

/// Stan interfejsu macOS: zakładka, nakładka odtwarzacza, głośność, klawiatura i mysz.
final class MacUI: ObservableObject {
    static let shared = MacUI()
    enum Panel { case none, options, list, epg, keys }
    @Published var section: MacSection = .live
    @Published var panel: Panel = .none
    @Published var overlay = true
    @Published var volume: Double = UserDefaults.standard.object(forKey: "macVolume") as? Double ?? 1
    @Published var query = ""
    /// rośnie, gdy pole szukania ma dostać kursor (⌘F)
    @Published var searchFocus = 0
    private var touched = Date()
    private var enteredFS = false
    private var timer: Timer?
    private var kindWatch: AnyCancellable?
    private var awake: NSObjectProtocol?
    /// stan „pełnego ekranu” sprzed uśpienia komputera
    var wasFull = false
    private let p = PlayerModel.shared

    var isFull: Bool { p.kind == .vod || (p.kind == .live && p.fullscreen) }
    private var window: NSWindow? { NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain } }
    private var windowFS: Bool { window?.styleMask.contains(.fullScreen) ?? false }

    func start() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in (self?.key(e) ?? false) ? nil : e }
        NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] e in (self?.scroll(e) ?? false) ? nil : e }
        // zegar nakładki działa tylko podczas odtwarzania – gdy nic nie gra, aplikacja nie budzi procesora co pół sekundy
        kindWatch = p.$kind.sink { [weak self] _ in
            // $kind wysyła wartość przed zmianą – stan czytamy chwilę później
            DispatchQueue.main.async { self?.updateTimer() }
        }
        updateTimer()
    }

    private func updateTimer() {
        if p.kind != .none {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.15   // system może zgrupować wybudzenia z innymi zadaniami
            RunLoop.main.add(t, forMode: .default)   // jak dotąd: nie w trakcie przeciągania suwaka / otwartego menu
            timer = t
        } else {
            // ostatni przebieg porządkuje stan po zakończeniu oglądania (nakładka, blokada uśpienia, pełny ekran)
            tick()
            timer?.invalidate(); timer = nil
        }
    }

    /// ruch myszy / klawisz: nakładka odtwarzacza zostaje na ekranie
    func poke() {
        touched = Date()
        if !overlay { overlay = true }
    }

    private func tick() {
        let playing = p.kind != .none
        if playing { wasFull = p.fullscreen }
        // nakładka znika po 3 s bez ruchu (panel opcji / listy zostaje, dopóki jest otwarty)
        if isFull, overlay, panel == .none, !p.paused, Date().timeIntervalSince(touched) > 3 {
            overlay = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        if !isFull && !overlay { overlay = true }
        // podczas oglądania ekran nie gaśnie i komputer nie zasypia
        if playing && !p.paused {
            if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "BynioTV: odtwarzanie") }
        } else if let a = awake {
            ProcessInfo.processInfo.endActivity(a); awake = nil
        }
        if playing { applyVolume() }
        // wyjście z pełnego ekranu systemowym przyciskiem / gestem: zostaje widok w oknie
        if enteredFS && !windowFS && !isFull { enteredFS = false }
    }

    // MARK: głośność
    func setVolume(_ v: Double) {
        volume = min(1, max(0, v))
        UserDefaults.standard.set(volume, forKey: "macVolume")
        applyVolume()
    }
    private func applyVolume() {
        let f = Float(volume)
        if abs(p.av.volume - f) > 0.004 { p.av.volume = f }
        let a: VLCAudio? = p.vlc.audio
        let want = Int32((volume * 100).rounded())
        if let a = a, a.volume != want { a.volume = want }
    }

    // MARK: odtwarzanie
    /// Kanał w podglądzie zakładki Live TV (obok listy) albo od razu na całe okno.
    func playLive(_ ch: Channel, in list: [Channel], full: Bool) {
        p.playLive(ch, in: list)
        p.fullscreen = full
        panel = .none
        poke()
    }

    /// F / dwuklik: podgląd → pełny ekran → z powrotem.
    func toggleFull() {
        guard p.kind != .none else { return }
        poke()
        if !isFull {
            p.fullscreen = true
            if !windowFS { enteredFS = true; window?.toggleFullScreen(nil) }
        } else if !windowFS {
            enteredFS = true; window?.toggleFullScreen(nil)
        } else {
            leaveFull()
        }
    }

    /// Esc / „Zamknij”: kanał wraca z pełnego ekranu do okna (podgląd w Live TV albo miniatura w dolnym pasku) i gra dalej; film się kończy.
    func leaveFull() {
        panel = .none
        if enteredFS && windowFS { window?.toggleFullScreen(nil) }
        enteredFS = false
        if p.kind == .live { p.fullscreen = false } else { p.stop() }
        overlay = true
    }

    func go(_ s: MacSection) {
        if isFull { return }
        section = s
    }

    // MARK: klawiatura
    private func key(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let typing = NSApp.keyWindow?.firstResponder is NSTextView
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if mods == [.command] {
            if let n = Int(ch), n >= 1, n <= MacSection.main.count { go(MacSection.main[n - 1]); return true }
            if ch == "f" { if !isFull { section = .search; searchFocus += 1 }; return true }
            if ch == "," { go(.settings); return true }
            return false
        }
        if !mods.isEmpty { return false }
        // dowolny klawisz kończy intro
        if IntroGate.shared.on { IntroGate.shared.skip(); return true }
        if typing {
            // Esc w polu tekstowym: oddaje klawiaturę odtwarzaczowi
            if e.keyCode == 53 { NSApp.keyWindow?.makeFirstResponder(nil); return true }
            return false
        }
        guard p.kind != .none else { return false }
        poke()
        switch e.keyCode {
        case 53:   // Esc
            if panel != .none { panel = .none } else if isFull { leaveFull() } else { return false }
            return true
        case 49: p.togglePause(); return true   // spacja
        case 51:   // Backspace
            if p.kind == .live { p.prevChannel(); return true }
            return false
        case 125: if p.kind == .live { p.zap(1) } else { setVolume(volume - 0.05) }; return true    // ↓
        case 126: if p.kind == .live { p.zap(-1) } else { setVolume(volume + 0.05) }; return true   // ↑
        case 123: if p.kind == .vod { p.seek(-10); return true }; return false   // ←
        case 124: if p.kind == .vod { p.seek(30); return true }; return false    // →
        default: break
        }
        switch ch {
        case "f": toggleFull(); return true
        case "l": if isFull && p.kind == .live { panel = panel == .list ? .none : .list; return true }
        case "o": if isFull { panel = panel == .options ? .none : .options; return true }
        case "p": if isFull && p.kind == .live { panel = panel == .epg ? .none : .epg; return true }
        case "m": if p.kind == .live { p.markGlitch(); return true }
        case "?", "h": if isFull { panel = panel == .keys ? .none : .keys; return true }
        default: break
        }
        return false
    }

    /// kółko myszy na pełnym ekranie = głośność (poza otwartymi panelami, które same się przewijają)
    private func scroll(_ e: NSEvent) -> Bool {
        guard isFull, panel == .none, abs(e.scrollingDeltaY) > 0 else { return false }
        poke()
        let step = e.hasPreciseScrollingDeltas ? Double(e.scrollingDeltaY) * 0.002 : Double(e.scrollingDeltaY) * 0.02
        setVolume(volume + step)
        return true
    }
}

/// Obraz odtwarzacza (VLC albo systemowy AVPlayer) – jeden widok przenoszony między podglądem a pełnym ekranem.
struct VideoSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> UIView {
        let v = UIView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        v.backgroundColor = .black
        PlayerModel.shared.attach(v)
        return v
    }
    func updateNSView(_ v: UIView, context: Context) {
        let vv = PlayerModel.shared.videoView
        if vv.superview !== v { PlayerModel.shared.attach(v) }
        vv.frame = v.bounds
        PlayerModel.shared.avView.frame = v.bounds
    }
}
