import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import Darwin
import os

/// Diagnostyka nieoczekiwanych wyjść z aplikacji.
/// - co 5 s zapisuje na dysk krótki „ślad”: co robi aplikacja (ekran, kanał, odtwarzacz, pamięć);
/// - przy błędzie programu (sygnał) albo wyjątku zapisuje jego rodzaj i stos wywołań do osobnego pliku;
/// - po następnym uruchomieniu raport mówi, czy poprzednie zakończyło się nieoczekiwanie i w jakim stanie.
///   Brak zapisu błędu przy rosnącej pamięci oznacza najpewniej zamknięcie przez system (za dużo pamięci).
enum Diag {
    private static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private static let crumbURL = caches.appendingPathComponent("slad.txt")
    private static let crashURL = caches.appendingPathComponent("blad.txt")
    private static var timer: Timer?
    private static var lastMemLog = Date.distantPast
    #if os(macOS)
    private static var lastCrumbKey = ""
    private static var lastCrumbAt = Date.distantPast
    #endif
    private static var peakMB = 0.0
    private(set) static var previousSummary = ""
    private static let statsLock = NSLock()
    private static var statsData = Data("{}".utf8)
    /// stan na żywo dla strony w przeglądarce (bez czekania na główny wątek)
    static func stats() -> Data { statsLock.lock(); defer { statsLock.unlock() }; return statsData }

    /// zajęta pamięć (MB) i ile zostało do limitu systemu (MB, 0 = nieznane)
    static func memory() -> (used: Double, left: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        let used = kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
        #if os(macOS)
        let left = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576 - used
        #else
        let left = Double(os_proc_available_memory()) / 1_048_576
        #endif
        return (used, left)
    }

    static func start() {
        // 1. poprzednie uruchomienie
        let crumb = (try? String(contentsOf: crumbURL, encoding: .utf8)) ?? ""
        let crash = (try? String(contentsOf: crashURL, encoding: .utf8)) ?? ""
        if crumb.contains("stan: na ekranie") {
            var s = "poprzednie uruchomienie zakończyło się nieoczekiwanie. Ostatni zapisany stan: \(crumb.replacingOccurrences(of: "\n", with: " | "))"
            if !crash.isEmpty { s += "\nZapis błędu:\n" + String(crash.prefix(6000)) }
            else { s += "\nBez zapisu błędu – najpewniej zamknięcie przez system (pamięć) albo zawieszenie." }
            previousSummary = s
            dlog("diagnostyka", s)
        } else if !crash.isEmpty {
            previousSummary = "zapis błędu z poprzedniego uruchomienia:\n" + String(crash.prefix(6000))
            dlog("diagnostyka", previousSummary)
        }
        try? FileManager.default.removeItem(at: crashURL)

        // 2. przechwytywanie błędów
        crashFD = open(crashURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        for s in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE] { signal(s, diagSignalHandler) }
        NSSetUncaughtExceptionHandler { e in
            let t = "wyjątek: \(e.name.rawValue) – \(e.reason ?? "")\n" + e.callStackSymbols.prefix(40).joined(separator: "\n") + "\n"
            if crashFD >= 0 { _ = t.withCString { write(crashFD, $0, strlen($0)) } }
        }

        // 3. ślad co 5 s, pamięć w dzienniku co minutę
        #if !os(macOS)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            let m = memory()
            dlog("pamięć", "ostrzeżenie systemu o pamięci: zajęte \(Int(m.used)) MB, do limitu \(Int(m.left)) MB – zwalniam okładki i podglądy")
            freeCaches()
        }
        #endif
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Task { @MainActor in tick() } }
        #if os(macOS)
        timer?.tolerance = 1   // Mac na baterii
        #endif
        Task { @MainActor in tick() }
    }

    /// zwalnianie pamięci, którą da się odtworzyć (okładki, podglądy kanałów)
    static func freeCaches() {
        ImageCache.shared.purgeMemory()
        LiveThumbs.shared.purge()
        URLCache.shared.removeAllCachedResponses()
    }

    @MainActor private static func tick() {
        let m = memory()
        peakMB = max(peakMB, m.used)
        let p = PlayerModel.shared
        #if os(macOS)
        let fg = true
        #else
        let fg = UIApplication.shared.applicationState != .background
        #endif
        var lines = [
            "czas: \(ISO8601DateFormatter().string(from: Date()))",
            "wersja: \(appVersion) (\(appBuild))",
            "stan: \(fg ? "na ekranie" : "w tle")",
            "pamięć: \(Int(m.used)) MB (najwięcej \(Int(peakMB)) MB, do limitu \(Int(m.left)) MB)",
        ]
        switch p.kind {
        case .live: lines.append("ogląda kanał: \(p.channel?.name ?? "?") – \(p.engineName), zapas \(PlayerStats.shared.cushion.s1) s")
        case .vod: lines.append("ogląda film/odcinek: \(p.title) – \(p.engineName)")
        default: lines.append("nic nie gra")
        }
        #if os(macOS)
        // Mac na baterii: ślad zapisujemy na dysk tylko, gdy zmienił się stan (poza czasem i pamięcią), albo co minutę –
        // wcześniej plik był nadpisywany co 5 s także wtedy, gdy nic nie grało
        let key = ([lines[2]] + lines.dropFirst(4)).joined(separator: "\n") + "|\(Int(m.used / 50))"
        if key != lastCrumbKey || Date().timeIntervalSince(lastCrumbAt) >= 60 {
            lastCrumbKey = key; lastCrumbAt = Date()
            try? lines.joined(separator: "\n").write(to: crumbURL, atomically: true, encoding: .utf8)
        }
        #else
        try? lines.joined(separator: "\n").write(to: crumbURL, atomically: true, encoding: .utf8)
        #endif
        var o: [String: Any] = ["mem": Int(m.used), "peak": Int(peakMB), "left": Int(m.left), "kind": p.kind == .live ? "live" : p.kind == .vod ? "vod" : "none"]
        if p.kind == .live {
            o["ch"] = p.channel?.name ?? ""; o["engine"] = p.engineName; o["cushion"] = PlayerStats.shared.cushion; o["stalls"] = p.sessionStalls
        } else if p.kind == .vod { o["ch"] = p.title; o["engine"] = p.engineName }
        if let d = try? JSONSerialization.data(withJSONObject: o) { statsLock.lock(); statsData = d; statsLock.unlock() }
        if Date().timeIntervalSince(lastMemLog) >= 60 {
            lastMemLog = Date()
            // bufory aplikacji osobno: jeśli one stoją, a całość rośnie, pamięć zajmuje sam odtwarzacz (Apple/VLC)
            dlog("pamięć", "zajęte \(Int(m.used)) MB, najwięcej \(Int(peakMB)) MB, do limitu \(Int(m.left)) MB; bufory aplikacji: kanał \(Int(Hub.shared.heldMB)) MB, odcinki dla odtwarzacza Apple \(Int(HLS.shared.heldMB)) MB (\(HLS.shared.count)), dziennik \(Log.shared.sizeKB) KB")
        }
        // mało pamięci do limitu – zwalniamy zawczasu, zanim system zamknie aplikację
        if m.left > 0 && m.left < 250 { freeCaches() }
    }

    /// przejście w tło / zamknięcie – ślad bez „na ekranie”, żeby nie zgłaszać tego jako awarii
    static func markBackground() {
        try? "stan: w tle\nczas: \(ISO8601DateFormatter().string(from: Date()))".write(to: crumbURL, atomically: true, encoding: .utf8)
    }
}

/// deskryptor pliku błędu otwarty zawczasu – w obsłudze sygnału nie wolno otwierać plików ani przydzielać pamięci
var crashFD: Int32 = -1
private let crashStack = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)

private func diagSignalHandler(_ sig: Int32) {
    if crashFD >= 0 {
        let name: StaticString
        switch sig {
        case SIGSEGV: name = "błąd programu: SIGSEGV (nieprawidłowy dostęp do pamięci)\n"
        case SIGBUS: name = "błąd programu: SIGBUS (nieprawidłowy dostęp do pamięci)\n"
        case SIGILL: name = "błąd programu: SIGILL\n"
        case SIGABRT: name = "błąd programu: SIGABRT (przerwanie – np. błąd w bibliotece)\n"
        case SIGTRAP: name = "błąd programu: SIGTRAP (błąd w kodzie Swift – np. poza zakresem, pusta wartość)\n"
        default: name = "błąd programu: SIGFPE\n"
        }
        _ = write(crashFD, name.utf8Start, name.utf8CodeUnitCount)
        let n = backtrace(crashStack, 64)
        backtrace_symbols_fd(crashStack, n, crashFD)
        fsync(crashFD)
    }
    signal(sig, SIG_DFL)
    raise(sig)
}
