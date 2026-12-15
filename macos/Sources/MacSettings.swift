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

    @Environment(\.macCompact) private var compact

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
        var icon: String {
            switch self {
            case .accounts: return "person.crop.circle"
            case .playback: return "play.rectangle"
            case .subs: return "captions.bubble"
            case .updates: return "arrow.down.circle"
            case .web: return "globe"
            case .lists: return "list.bullet"
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Tab.allCases) { t in
                    Button { tab = t } label: {
                        HStack(spacing: 10) {
                            Image(systemName: t.icon).font(.system(size: 13, weight: .medium)).frame(width: 18)
                            Text(t.title).font(.system(size: 13, weight: tab == t ? .semibold : .regular)).lineLimit(1)
                        }
                        .padding(.horizontal, 12).frame(height: 36).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(MRow(selected: tab == t, radius: 9, accent: true))
                    .help(t.title)
                }
                Spacer()
                Text("BynioTV \(appVersion) (budowanie \(appBuild))").font(.system(size: 11)).foregroundStyle(M.text3).padding(.horizontal, 12)
            }
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 16)
            .frame(width: compact ? 220 : 260)
            Rectangle().fill(Color.white.opacity(0.05)).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(tab.title).font(MFont.section)
                    pane
                }
                .padding(.horizontal, compact ? 24 : 36).padding(.top, 4).padding(.bottom, 32)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $edit) { p in MacProfileForm(editing: p) { edit = nil }.environmentObject(store).background(M.side) }
        .sheet(isPresented: $adding) { MacProfileForm(editing: nil) { adding = false }.environmentObject(store).background(M.side) }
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
            MGroup(footer: "Ukrywanie kanału: prawy przycisk myszy na kanale w Live TV. Porządkowanie kategorii (ukrywanie, nazwy, kolejność): strona ustawień w przeglądarce.") {
                MGroupRow(divider: false) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Domyślne listy").font(.system(size: 13.5))
                            Text("ukryte pozycje, nazwy i kolejność wrócą do ustawień dostawcy").font(.system(size: 11.5)).foregroundStyle(M.text3)
                        }
                        Spacer()
                        Button("Przywróć domyślne listy tego konta") { resetAsk = true }.buttonStyle(MButton())
                    }
                }
            }
        }
    }

    @ViewBuilder private var accounts: some View {
        MGroup("Konta Xtream", footer: lib.accountInfo.isEmpty ? nil : lib.accountInfo) {
            ForEach(Array(store.profiles.enumerated()), id: \.element.id) { i, p in
                MGroupRow(divider: i < store.profiles.count - 1) {
                    HStack(spacing: 12) {
                        Button {
                            if store.currentId != p.id { PlayerModel.shared.stop(); lib.reset(); store.currentId = p.id }
                        } label: {
                            HStack(spacing: 12) {
                                Text(String(p.name.prefix(1)).uppercased()).font(.system(size: 13, weight: .semibold)).foregroundStyle(M.goldHi)
                                    .frame(width: 30, height: 30).background(Circle().fill(M.gold.opacity(0.16)))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(M.text)
                                    Text(p.id == store.currentId ? "Aktywne konto" : "Kliknij, aby przełączyć").font(.system(size: 11.5)).foregroundStyle(p.id == store.currentId ? M.gold : M.text3)
                                }
                                Spacer(minLength: 8)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("Edytuj") { edit = p }.buttonStyle(MButton())
                        Button("Usuń") {
                            store.profiles.removeAll { $0.id == p.id }
                            if store.currentId == p.id { lib.reset(); store.currentId = store.profiles.first?.id }
                        }.buttonStyle(MButton(.quiet))
                    }
                }
            }
        }
        HStack(spacing: 10) {
            Button { adding = true } label: { Label("Dodaj konto", systemImage: "plus") }.buttonStyle(MButton(primary: true))
            Button { Task { await lib.load(force: true) } } label: { Label("Odśwież listy", systemImage: "arrow.clockwise") }.buttonStyle(MButton())
        }
    }

    @ViewBuilder private var playback: some View {
        MGroup("Opóźnienie / zapas na żywo") {
            ForEach(Array(LatencyMode.allCases.enumerated()), id: \.element) { i, m in
                choice(m.title, store.settings.latency == m, last: i == LatencyMode.allCases.count - 1) { store.settings.latency = m }
            }
        }
        MGroup("Odtwarzacz kanałów na żywo") {
            let engines = [("auto", "Automatyczny – Apple, a VLC dla nietypowych formatów (zalecane)"), ("apple", "Zawsze systemowy Apple"), ("vlc", "Zawsze VLC")]
            ForEach(Array(engines.enumerated()), id: \.offset) { i, e in
                choice(e.1, (store.settings.engine ?? "auto") == e.0, last: i == engines.count - 1) { store.settings.engine = e.0 }
            }
        }
        MGroup("Obraz i źródła") {
            MGroupRow { toggle("Usuwanie przeplotu w VLC (1080i/576i)", $store.settings.deinterlace) }
            MGroupRow(divider: false) { toggle("Automatyczne zapasowe źródło, gdy kanał się zacina", $store.settings.autoAlt) }
        }
        MGroup("Jednoczesne połączenia", footer: connTest.lines.isEmpty ? "Test otwiera na każdym koncie dwa kanały naraz na kilkanaście sekund (ok. 1 min na konto). Uruchamiaj, gdy nic nie gra." : nil) {
            MGroupRow(divider: !connTest.lines.isEmpty) {
                HStack {
                    Text("Czy konta pozwalają na dwa połączenia naraz?").font(.system(size: 13.5))
                    Spacer()
                    Button(connTest.running ? "Test trwa…" : "Sprawdź") { connTest.run() }.buttonStyle(MButton()).disabled(connTest.running)
                }
            }
            if !connTest.lines.isEmpty {
                MGroupRow(divider: false) { note(connTest.lines.joined(separator: "\n")) }
            }
        }
    }

    @ViewBuilder private var subsPane: some View {
        MGroup("Napisy i odcinki") {
            MGroupRow { toggle("Polskie napisy automatycznie, gdy dźwięk nie jest po polsku", $store.settings.autoSubs) }
            MGroupRow(divider: false) { toggle("Seriale: następny odcinek włącza się sam", $store.settings.autoNext) }
        }
        MGroup("Wygląd napisów pobranych z internetu") {
            MGroupRow { pick("Wielkość", AppSettings.subSizes, $store.settings.subSize) }
            MGroupRow { pick("Tło", AppSettings.subBgs, $store.settings.subBg) }
            MGroupRow { pick("Kolor", AppSettings.subColors, $store.settings.subColor) }
            MGroupRow(divider: false) { pick("Położenie", AppSettings.subPoss, $store.settings.subPos) }
        }
        MGroup("Program TV") {
            MGroupRow(divider: false) { toggle("Zewnętrzny program TV, gdy dostawca go nie podaje", $store.settings.extEpg) }
        }
        MGroup("Klucze serwisów", footer: "Ocena Filmweb i polskie opisy działają bez klucza.") {
            MGroupRow { key("Klucz API OpenSubtitles (napisy)", $store.settings.osKey) }
            MGroupRow { key("Login OpenSubtitles (opcjonalnie)", $store.settings.osUser) }
            MGroupRow { SecureField("Hasło OpenSubtitles (opcjonalnie)", text: $store.settings.osPass).textFieldStyle(.roundedBorder).frame(maxWidth: 420) }
            MGroupRow(divider: false) { key("Klucz OMDb (ocena IMDb)", $store.settings.omdbKey) }
        }
    }

    @ViewBuilder private var updates: some View {
        MGroup(footer: "Aplikacja sama pobiera nową wersję z github.com/kowalioza/wujatv, podmienia się i uruchamia ponownie. Na macOS nie ma certyfikatu, który wygasa – nic nie trzeba odświeżać.") {
            MGroupRow {
                HStack {
                    Text("Zainstalowana wersja").font(.system(size: 13.5))
                    Spacer()
                    Text("\(appVersion) (budowanie \(appBuild))").font(.system(size: 13)).foregroundStyle(M.text2)
                }
            }
            MGroupRow(divider: upd.newer && !upd.notes.isEmpty) {
                HStack(spacing: 12) {
                    Text(upd.status.isEmpty ? " " : upd.status).font(.system(size: 13)).foregroundStyle(upd.newer ? M.goldHi : M.text2)
                    Spacer()
                    Button("Sprawdź teraz") { Task { await upd.check(auto: false) } }.buttonStyle(MButton()).disabled(upd.busy)
                    if upd.newer { Button(upd.busy ? "Instaluję…" : "Zainstaluj i uruchom ponownie") { Task { await upd.install() } }.buttonStyle(MButton(primary: true)).disabled(upd.busy) }
                }
            }
            if upd.newer && !upd.notes.isEmpty {
                MGroupRow(divider: false) { note(upd.notes.map { "• " + $0 }.joined(separator: "\n")) }
            }
        }
    }

    @ViewBuilder private var web: some View {
        let port = String(LocalServer.shared.port)
        let addr = "http://\(localIPAddress() ?? "localhost"):\(port)"
        MGroup("Strona ustawień w przeglądarce", footer: "Konta, klucze, kategorie, Centrum wydarzeń, kopia zapasowa i raport. Kod zmienia się po każdym uruchomieniu aplikacji. Raport: \(addr)/raport.txt") {
            MGroupRow {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Na komputerze lub telefonie w tej samej sieci otwórz").font(.system(size: 12)).foregroundStyle(M.text3)
                    Text(addr).font(.system(size: 20, weight: .semibold)).textSelection(.enabled)
                }
            }
            MGroupRow {
                HStack {
                    Text("Kod").font(.system(size: 13.5))
                    Spacer()
                    Text(LocalServer.shared.code).font(.system(size: 20, weight: .semibold)).foregroundStyle(M.goldHi).textSelection(.enabled)
                }
            }
            MGroupRow(divider: false) {
                HStack(spacing: 10) {
                    Button("Otwórz na tym komputerze") { if let u = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(u) } }.buttonStyle(MButton())
                    Button("Kopiuj adres") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(addr, forType: .string) }.buttonStyle(MButton())
                }
            }
        }
        MGroup("Synchronizacja z Apple TV", footer: sync.paired
               ? "Konta, ulubione, ukryte pozycje, nazwy i kolejność list oraz klucze serwisów są takie same na obu urządzeniach – zmiana na jednym trafia na drugie po kilku sekundach (gdy oba mają otwartą aplikację)."
               : "Na Apple TV otwórz Ustawienia → „Ustawienia z przeglądarki” i przepisz stamtąd adres oraz kod. Ten komputer przejmie konta i listy z Apple TV, a potem oba urządzenia będą się same uzgadniać.") {
            if sync.paired {
                MGroupRow {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(M.gold)
                        Text("Połączono z \(sync.peer)").font(.system(size: 13.5))
                        Spacer()
                    }
                }
                if !sync.status.isEmpty { MGroupRow { note(sync.status) } }
                MGroupRow(divider: false) {
                    HStack(spacing: 10) {
                        Button("Synchronizuj teraz") { sync.runNow() }.buttonStyle(MButton())
                        Button("Rozłącz") { sync.unpair() }.buttonStyle(MButton(.quiet))
                    }
                }
            } else {
                MGroupRow(divider: !sync.status.isEmpty) {
                    HStack(spacing: 10) {
                        TextField("Adres Apple TV, np. 192.168.1.24:8090", text: $syncHost).textFieldStyle(.roundedBorder).frame(width: 280)
                        TextField("Kod", text: $syncCode).textFieldStyle(.roundedBorder).frame(width: 80)
                        Button(syncBusy ? "Łączę…" : "Połącz") {
                            syncBusy = true
                            Task { await sync.pair(host: syncHost, code: syncCode); syncBusy = false }
                        }.buttonStyle(MButton(primary: true)).disabled(syncBusy || syncHost.isEmpty || syncCode.isEmpty)
                    }
                }
                if !sync.status.isEmpty { MGroupRow(divider: false) { note(sync.status) } }
            }
        }
        MGroup("Kopia zapasowa", footer: "Konta, ustawienia, ulubione i edycja list. Kopię z Apple TV pobierzesz na stronie ustawień Apple TV (adres widać tam w Ustawieniach → Ustawienia z przeglądarki).") {
            MGroupRow(divider: !backupNote.isEmpty) {
                HStack(spacing: 10) {
                    Button("Wczytaj kopię z pliku…") { importBackup() }.buttonStyle(MButton())
                    Button("Zapisz kopię do pliku…") { exportBackup() }.buttonStyle(MButton())
                }
            }
            if !backupNote.isEmpty { MGroupRow(divider: false) { note(backupNote) } }
        }
        MGroup("Raport diagnostyczny") {
            MGroupRow(divider: false) {
                HStack {
                    Text("Zapis raportu z odtwarzania do pliku").font(.system(size: 13.5))
                    Spacer()
                    Button("Zapisz raport do pliku…") { saveReport() }.buttonStyle(MButton())
                }
            }
        }
    }

    // MARK: drobne elementy
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(M.text2).fixedSize(horizontal: false, vertical: true) }
    /// wiersz wyboru jednej z opcji (zaznaczona – złoty znacznik)
    private func choice(_ t: String, _ on: Bool, last: Bool, _ action: @escaping () -> Void) -> some View {
        MGroupRow(divider: !last) {
            Button(action: action) {
                HStack {
                    Text(t).font(.system(size: 13.5, weight: on ? .medium : .regular)).foregroundStyle(M.text)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 15)).foregroundStyle(on ? M.gold : M.text3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
    private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) { Text(t).font(.system(size: 13.5)) }.toggleStyle(.switch).tint(M.gold)
    }
    private func pick(_ t: String, _ names: [String], _ b: Binding<Int>) -> some View {
        HStack {
            Text(t).font(.system(size: 13.5))
            Spacer()
            Picker(t, selection: b) { ForEach(Array(names.enumerated()), id: \.offset) { i, n in Text(n).tag(i) } }.labelsHidden().frame(maxWidth: 220)
        }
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
