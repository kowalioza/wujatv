import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Ustawienia: te same działy co na Apple TV (wspólne ustawienia odtwarzacza) + aktualizacja aplikacji na macOS.
struct MacSettings: View {
    @EnvironmentObject var store: Store
    @ObservedObject var upd = MacUpdater.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var connTest = ConnLimitTest.shared
    @ObservedObject var sync = Sync.shared
    @State private var syncHost = ""
    @State private var syncCode = ""
    @State private var syncBusy = false
    @State private var edit: Profile?
    @State private var adding = false
    @State private var resetAsk = false
    @State private var backupNote = ""
    @State private var tab: Tab = .accounts

    enum Tab: String, CaseIterable, Identifiable {
        case accounts, playback, subs, updates, web, lists
        var id: String { rawValue }
        var title: String {
            switch self {
            case .accounts: return "Konta"
            case .playback: return "Odtwarzanie"
            case .subs: return "Napisy, opisy i program TV"
            case .updates: return "Aktualizacje"
            case .web: return "Przeglądarka, kopia i raport"
            case .lists: return "Listy"
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ustawienia").font(.system(size: 22, weight: .heavy)).padding(.horizontal, 10).padding(.bottom, 10)
                ForEach(Tab.allCases) { t in
                    Button { tab = t } label: {
                        Text(t.title).font(.system(size: 13, weight: tab == t ? .bold : .medium)).padding(.horizontal, 10).frame(height: 32).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(MRow(selected: tab == t, radius: 7))
                }
                Spacer()
                Text("BynioTV \(appVersion) (budowanie \(appBuild))").font(.system(size: 11)).foregroundStyle(M.dim).padding(.horizontal, 10)
            }
            .padding(.horizontal, 8).padding(.bottom, 14)
            .frame(width: 240)
            Rectangle().fill(Color(hex: "#26262E")).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tab.title).font(.system(size: 18, weight: .heavy)).padding(.bottom, 4)
                    pane
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 28)
        .sheet(item: $edit) { p in MacProfileForm(editing: p) { edit = nil }.environmentObject(store).background(M.bg) }
        .sheet(isPresented: $adding) { MacProfileForm(editing: nil) { adding = false }.environmentObject(store).background(M.bg) }
        .alert("Przywrócić domyślne listy?", isPresented: $resetAsk) {
            Button("Przywróć", role: .destructive) {
                let pre = "\(store.currentId ?? "-"):"
                store.edits = store.edits.filter { !$0.key.hasPrefix(pre) }
            }
            Button("Anuluj", role: .cancel) {}
        } message: { Text("Ukryte pozycje wrócą, nazwy i kolejność będą jak u dostawcy. Ulubione zostają.") }
    }

    @ViewBuilder private var pane: some View {
        switch tab {
        case .accounts: accounts
        case .playback: playback
        case .subs: subsPane
        case .updates: updates
        case .web: web
        case .lists:
            note("Ukrywanie kanału: prawy przycisk myszy na kanale w Live TV. Porządkowanie kategorii (ukrywanie, nazwy, kolejność): strona ustawień w przeglądarce.")
            Button("Przywróć domyślne listy tego konta") { resetAsk = true }.buttonStyle(MButton())
        }
    }

    @ViewBuilder private var accounts: some View {
        ForEach(store.profiles) { p in
            HStack(spacing: 8) {
                Button {
                    if store.currentId != p.id { PlayerModel.shared.stop(); lib.reset(); store.currentId = p.id }
                } label: { row(p.name, p.id == store.currentId) }
                .buttonStyle(MRow(radius: 8))
                Button("Edytuj") { edit = p }.buttonStyle(MButton())
                Button("Usuń") {
                    store.profiles.removeAll { $0.id == p.id }
                    if store.currentId == p.id { lib.reset(); store.currentId = store.profiles.first?.id }
                }.buttonStyle(MButton())
            }
        }
        HStack(spacing: 10) {
            Button("＋ Dodaj konto") { adding = true }.buttonStyle(MButton())
            Button("↻ Odśwież listy") { Task { await lib.load(force: true) } }.buttonStyle(MButton())
        }
        if !lib.accountInfo.isEmpty { note(lib.accountInfo) }
    }

    @ViewBuilder private var playback: some View {
        head("Opóźnienie / zapas na żywo")
        ForEach(LatencyMode.allCases) { m in
            Button { store.settings.latency = m } label: { row(m.title, store.settings.latency == m) }.buttonStyle(MRow(radius: 8))
        }
        head("Odtwarzacz kanałów na żywo")
        ForEach([("auto", "Automatyczny – Apple, a VLC dla nietypowych formatów (zalecane)"), ("apple", "Zawsze systemowy Apple"), ("vlc", "Zawsze VLC")], id: \.0) { e in
            Button { store.settings.engine = e.0 } label: { row(e.1, (store.settings.engine ?? "auto") == e.0) }.buttonStyle(MRow(radius: 8))
        }
        Toggle("Usuwanie przeplotu w VLC (1080i/576i)", isOn: $store.settings.deinterlace)
        Toggle("Automatyczne zapasowe źródło, gdy kanał się zacina", isOn: $store.settings.autoAlt)
        head("Jednoczesne połączenia")
        Button(connTest.running ? "Test trwa…" : "Sprawdź, czy konta pozwalają na dwa połączenia naraz") { connTest.run() }.buttonStyle(MButton()).disabled(connTest.running)
        note(connTest.lines.isEmpty ? "Test otwiera na każdym koncie dwa kanały naraz na kilkanaście sekund (ok. 1 min na konto). Uruchamiaj, gdy nic nie gra." : connTest.lines.joined(separator: "\n"))
    }

    @ViewBuilder private var subsPane: some View {
        Toggle("Polskie napisy automatycznie, gdy dźwięk nie jest po polsku", isOn: $store.settings.autoSubs)
        Toggle("Seriale: następny odcinek włącza się sam", isOn: $store.settings.autoNext)
        head("Wygląd napisów pobranych z internetu")
        pick("Wielkość", AppSettings.subSizes, $store.settings.subSize)
        pick("Tło", AppSettings.subBgs, $store.settings.subBg)
        pick("Kolor", AppSettings.subColors, $store.settings.subColor)
        pick("Położenie", AppSettings.subPoss, $store.settings.subPos)
        head("Program TV")
        Toggle("Zewnętrzny program TV, gdy dostawca go nie podaje", isOn: $store.settings.extEpg)
        head("Klucze serwisów")
        key("Klucz API OpenSubtitles (napisy)", $store.settings.osKey)
        key("Login OpenSubtitles (opcjonalnie)", $store.settings.osUser)
        SecureField("Hasło OpenSubtitles (opcjonalnie)", text: $store.settings.osPass).textFieldStyle(.roundedBorder).frame(maxWidth: 420)
        key("Klucz OMDb (ocena IMDb)", $store.settings.omdbKey)
        note("Ocena Filmweb i polskie opisy działają bez klucza.")
    }

    @ViewBuilder private var updates: some View {
        note("Zainstalowana wersja: \(appVersion) (budowanie \(appBuild))")
        Text(upd.status).font(.system(size: 13)).foregroundStyle(upd.newer ? M.gold : M.soft)
        if upd.newer && !upd.notes.isEmpty { note(upd.notes.map { "• " + $0 }.joined(separator: "\n")) }
        HStack(spacing: 10) {
            Button("Sprawdź teraz") { Task { await upd.check(auto: false) } }.buttonStyle(MButton()).disabled(upd.busy)
            if upd.newer { Button(upd.busy ? "Instaluję…" : "Zainstaluj i uruchom ponownie") { Task { await upd.install() } }.buttonStyle(MButton(primary: true)).disabled(upd.busy) }
        }
        note("Aplikacja sama pobiera nową wersję z github.com/kowalioza/wujatv, podmienia się i uruchamia ponownie. Na macOS nie ma certyfikatu, który wygasa – nic nie trzeba odświeżać.")
    }

    @ViewBuilder private var web: some View {
        let port = String(LocalServer.shared.port)
        let addr = "http://\(localIPAddress() ?? "localhost"):\(port)"
        note("Strona ustawień (konta, klucze, kategorie, Centrum wydarzeń, kopia zapasowa, raport). Na komputerze lub telefonie w tej samej sieci otwórz:")
        Text(addr).font(.system(size: 20, weight: .heavy)).textSelection(.enabled)
        Text("Kod: \(LocalServer.shared.code)").font(.system(size: 20, weight: .heavy)).textSelection(.enabled)
        HStack(spacing: 10) {
            Button("Otwórz na tym komputerze") { if let u = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(u) } }.buttonStyle(MButton())
            Button("Kopiuj adres") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(addr, forType: .string) }.buttonStyle(MButton())
        }
        note("Kod zmienia się po każdym uruchomieniu aplikacji. Raport: \(addr)/raport.txt")
        head("Synchronizacja z Apple TV")
        if sync.paired {
            note("Połączono z \(sync.peer). Konta, ulubione, ukryte pozycje, nazwy i kolejność list oraz klucze serwisów są takie same na obu urządzeniach – zmiana na jednym trafia na drugie po kilku sekundach (gdy oba mają otwartą aplikację).")
            if !sync.status.isEmpty { note(sync.status) }
            HStack(spacing: 10) {
                Button("Synchronizuj teraz") { sync.runNow() }.buttonStyle(MButton())
                Button("Rozłącz") { sync.unpair() }.buttonStyle(MButton())
            }
        } else {
            note("Na Apple TV otwórz Ustawienia → „Ustawienia z przeglądarki” i przepisz stamtąd adres oraz kod. Ten komputer przejmie konta i listy z Apple TV, a potem oba urządzenia będą się same uzgadniać.")
            HStack(spacing: 10) {
                TextField("Adres Apple TV, np. 192.168.1.24:8090", text: $syncHost).textFieldStyle(.roundedBorder).frame(width: 280)
                TextField("Kod", text: $syncCode).textFieldStyle(.roundedBorder).frame(width: 80)
                Button(syncBusy ? "Łączę…" : "Połącz") {
                    syncBusy = true
                    Task { await sync.pair(host: syncHost, code: syncCode); syncBusy = false }
                }.buttonStyle(MButton(primary: true)).disabled(syncBusy || syncHost.isEmpty || syncCode.isEmpty)
            }
            if !sync.status.isEmpty { note(sync.status) }
        }
        head("Kopia zapasowa (konta, ustawienia, ulubione, edycja list)")
        HStack(spacing: 10) {
            Button("Wczytaj kopię z pliku…") { importBackup() }.buttonStyle(MButton())
            Button("Zapisz kopię do pliku…") { exportBackup() }.buttonStyle(MButton())
        }
        if !backupNote.isEmpty { note(backupNote) }
        note("Kopię z Apple TV pobierzesz na stronie ustawień Apple TV (adres widać tam w Ustawieniach → Ustawienia z przeglądarki).")
        head("Raport diagnostyczny")
        Button("Zapisz raport do pliku…") { saveReport() }.buttonStyle(MButton())
    }

    // MARK: drobne elementy
    private func head(_ t: String) -> some View { Text(t).font(.system(size: 14, weight: .bold)).padding(.top, 8) }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(M.soft).fixedSize(horizontal: false, vertical: true) }
    private func row(_ t: String, _ on: Bool) -> some View {
        HStack { Text(t).font(.system(size: 13, weight: on ? .bold : .regular)); Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(M.gold) } }
            .padding(.horizontal, 10).frame(height: 32).frame(maxWidth: .infinity)
    }
    private func pick(_ t: String, _ names: [String], _ b: Binding<Int>) -> some View {
        Picker(t, selection: b) { ForEach(Array(names.enumerated()), id: \.offset) { i, n in Text(n).tag(i) } }.frame(maxWidth: 360)
    }
    private func key(_ t: String, _ b: Binding<String>) -> some View {
        TextField(t, text: b).textFieldStyle(.roundedBorder).frame(maxWidth: 420)
    }

    // MARK: kopia i raport
    private func importBackup() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) else { return }
        if let err = store.importConfig(d) { backupNote = "Nie udało się wczytać kopii: \(err)" }
        else { backupNote = "Kopia wczytana."; lib.reset(); Task { await lib.load(force: true) } }
    }
    private func exportBackup() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "BynioTV-kopia.json"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try store.exportConfig().write(to: u); backupNote = "Kopia zapisana (zawiera dane logowania kont – nie udostępniaj jej)." }
        catch { backupNote = "Nie udało się zapisać: \(error.localizedDescription)" }
    }
    private func saveReport() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "BynioTV-raport.txt"
        guard p.runModal() == .OK, let u = p.url else { return }
        try? PlayerModel.shared.report().write(to: u, atomically: true, encoding: .utf8)
    }
}

// MARK: - Aktualizacja aplikacji (pobranie nowej wersji z GitHuba, podmiana i ponowne uruchomienie)

@MainActor
final class MacUpdater: ObservableObject {
    static let shared = MacUpdater()
    @Published var latest: String?
    @Published var notes: [String] = []
    @Published var status = ""
    @Published var busy = false
    private var build = 0
    private var zipURL: URL?
    private var sha = ""
    static let url = URL(string: "https://raw.githubusercontent.com/kowalioza/wujatv/main/macos-dist/latest.json")!

    /// nowsza = większy numer budowania (numer wersji może zostać ten sam przy poprawkach silnika)
    var newer: Bool { build > (Int(appBuild) ?? 0) }

    func check(auto: Bool) async {
        status = "Sprawdzam…"
        do {
            var r = URLRequest(url: MacUpdater.url); r.cachePolicy = .reloadIgnoringLocalCacheData; r.timeoutInterval = 15
            let (d, _) = try await URLSession.shared.data(for: r)
            guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let v = o["version"] as? String else { status = "Nieprawidłowa odpowiedź"; return }
            build = o["build"] as? Int ?? 0
            zipURL = (o["url"] as? String).flatMap { URL(string: $0) }
            sha = o["sha256"] as? String ?? ""
            latest = "\(v) (\(build))"; notes = o["notes"] as? [String] ?? []
            status = newer ? "Dostępna nowa wersja \(v) (budowanie \(build))" : "Masz najnowszą wersję (\(appVersion), budowanie \(appBuild))"
            dlog("aktualizacje", "najnowsze budowanie: \(build), zainstalowane: \(appBuild)")
        } catch {
            status = "Nie udało się sprawdzić: \(error.localizedDescription)"
        }
    }

    func install() async {
        guard newer, let zip = zipURL, !busy else { return }
        let app = Bundle.main.bundleURL
        if app.path.contains("/AppTranslocation/") {
            status = "Najpierw przenieś BynioTV do folderu Programy (Aplikacje) i uruchom stamtąd – z folderu Pobrane macOS uruchamia aplikację w trybie tylko do odczytu."
            return
        }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            status = "Brak prawa zapisu w folderze z aplikacją (\(app.deletingLastPathComponent().path)) – pobierz nową wersję ręcznie z GitHuba."
            return
        }
        busy = true; status = "Pobieram nową wersję…"
        defer { busy = false }
        do {
            let (tmp, _) = try await URLSession.shared.download(from: zip)
            let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
            let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard sha.isEmpty || got == sha else { status = "Pobrany plik jest uszkodzony (suma kontrolna się nie zgadza) – spróbuj ponownie."; return }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bynio-upd-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard run("/usr/bin/ditto", ["-x", "-k", tmp.path, dir.path]) == 0 else { status = "Nie udało się rozpakować nowej wersji."; return }
            let fresh = dir.appendingPathComponent("BynioTV.app")
            guard FileManager.default.fileExists(atPath: fresh.appendingPathComponent("Contents/MacOS").path) else { status = "W pobranym pliku nie ma aplikacji."; return }
            status = "Podmieniam aplikację i uruchamiam ponownie…"
            PlayerModel.shared.stop()
            Store.shared.saveRuntime()
            Log.shared.flush()
            // podmiana po zamknięciu tej kopii: stara wersja wraca, gdyby przeniesienie nowej się nie udało
            let script = """
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
            /usr/bin/xattr -dr com.apple.quarantine "$1" 2>/dev/null
            rm -rf "$2.stara"
            mv "$2" "$2.stara" && { mv "$1" "$2" && rm -rf "$2.stara" || mv "$2.stara" "$2"; }
            /usr/bin/open "$2"
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "sh", fresh.path, app.path]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            status = "Aktualizacja nie powiodła się: \(error.localizedDescription)"
        }
    }

    private func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
