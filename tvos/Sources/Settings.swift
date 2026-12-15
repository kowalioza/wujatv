import SwiftUI

/// Ustawienia: po lewej lista działów, po prawej opcje wybranego działu (ten sam układ co Live TV – pewna nawigacja pilotem).
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var upd = Updater.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var connTest = ConnLimitTest.shared
    @ObservedObject var sync = Sync.shared
    @State private var edit: Profile?
    @State private var adding = false
    @State private var resetAsk = false
    @State private var tab: Tab = .accounts
    @FocusState private var menuFocus: Tab?

    enum Tab: String, CaseIterable, Identifiable {
        case accounts, playback, subs, updates, web, lists
        var id: String { rawValue }
        var title: String {
            switch self {
            case .accounts: return "Konta"
            case .playback: return "Odtwarzanie"
            case .subs: return "Napisy, opisy i program TV"
            case .updates: return "Aktualizacje"
            case .web: return "Ustawienia z przeglądarki"
            case .lists: return "Listy"
            }
        }
        var icon: String {
            switch self {
            case .accounts: return "person.crop.circle"
            case .playback: return "play.rectangle"
            case .subs: return "captions.bubble"
            case .updates: return "arrow.down.circle"
            case .web: return "laptopcomputer.and.iphone"
            case .lists: return "list.bullet"
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Ustawienia").font(TVFont.screen).foregroundStyle(TV.text).padding(.bottom, 10).padding(.horizontal, 20)
                ForEach(Tab.allCases) { t in
                    Button { tab = t } label: {
                        HStack(spacing: 18) { Image(systemName: t.icon).font(.system(size: 26)).frame(width: 40); Text(t.title).font(.system(size: 27, weight: .medium)).lineLimit(1); Spacer() }
                    }
                    .buttonStyle(TVRowStyle(selected: tab == t, radius: 14, padV: 16))
                    .focused($menuFocus, equals: t)
                }
                Spacer()
                Text("BynioTV \(appVersion) (budowanie \(appBuild))").font(.system(size: 20)).foregroundStyle(TV.text3).padding(.horizontal, 20)
            }
            .frame(width: 520)
            .focusSection()
            .onChange(of: menuFocus) { f in if let f = f { tab = f } }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tab.title).font(.system(size: 40, weight: .bold)).foregroundStyle(TV.text).padding(.bottom, 6)
                    pane
                }
                .padding(40)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(TV.panel.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(TV.borderSoft, lineWidth: 1))
                .padding(.bottom, W.marginV)
            }
            .focusSection()
        }
        .padding(.horizontal, TV.marginH)
        .sheet(item: $edit) { p in ProfileForm(editing: p).environmentObject(store) }
        .sheet(isPresented: $adding) { ProfileForm(editing: nil).environmentObject(store) }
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
        case .accounts:
            ForEach(store.profiles) { p in
                HStack(spacing: 14) {
                    Button {
                        if store.currentId != p.id { PlayerModel.shared.stop(); lib.reset(); store.currentId = p.id }
                    } label: {
                        HStack { Text(p.name).font(.system(size: 24, weight: .semibold)); Spacer(); if p.id == store.currentId { Image(systemName: "checkmark.circle.fill") } }
                    }
                    .buttonStyle(TVRowStyle(selected: p.id == store.currentId, radius: 12))
                    Button("Edytuj") { edit = p }.buttonStyle(TVButtonStyle(size: 24))
                    Button("Usuń") {
                        store.profiles.removeAll { $0.id == p.id }
                        if store.currentId == p.id { lib.reset(); store.currentId = store.profiles.first?.id }
                    }.buttonStyle(TVButtonStyle(size: 24))
                }
            }
            HStack(spacing: 18) {
                Button("＋ Dodaj konto") { adding = true }.buttonStyle(TVButtonStyle(size: 24))
                Button("↻ Odśwież listy") { Task { await lib.load(force: true) } }.buttonStyle(TVButtonStyle(size: 24))
            }
            if !lib.accountInfo.isEmpty { note(lib.accountInfo) }
        case .playback:
            head("Opóźnienie / zapas na żywo")
            ForEach(LatencyMode.allCases) { m in
                Button { store.settings.latency = m } label: { row(m.title, store.settings.latency == m) }
                    .buttonStyle(TVRowStyle(selected: store.settings.latency == m, radius: 12, padV: 10))
            }
            head("Odtwarzacz kanałów na żywo")
            ForEach([("auto", "Automatyczny – Apple, a VLC dla nietypowych formatów (zalecane)"), ("apple", "Zawsze systemowy Apple"), ("vlc", "Zawsze VLC")], id: \.0) { e in
                Button { store.settings.engine = e.0 } label: { row(e.1, (store.settings.engine ?? "auto") == e.0) }
                    .buttonStyle(TVRowStyle(selected: (store.settings.engine ?? "auto") == e.0, radius: 12, padV: 10))
            }
            toggle("Usuwanie przeplotu w VLC (1080i/576i)", $store.settings.deinterlace)
            toggle("Przełączaj ekran 50/60 Hz dla kanałów z USA (ekran gaśnie na 1–2 s)", $store.settings.matchRate)
            toggle("Automatyczne zapasowe źródło, gdy kanał się zacina", $store.settings.autoAlt)
            head("Jednoczesne połączenia")
            Button { connTest.run() } label: {
                Text(connTest.running ? "Test trwa…" : "Sprawdź, czy konta pozwalają na dwa połączenia naraz").font(.system(size: 22, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(TVRowStyle(radius: 12, padV: 10))
            .disabled(connTest.running)
            Text(connTest.lines.isEmpty ? "Test otwiera na każdym koncie dwa kanały naraz na kilkanaście sekund (ok. 1 min na konto). Uruchamiaj, gdy nic nie gra. Gdy konto pozwala na dwa połączenia, zmiana kanału nie czeka już na zwolnienie poprzedniego." : connTest.lines.joined(separator: "\n"))
                .font(.system(size: 19)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .subs:
            toggle("Polskie napisy automatycznie, gdy dźwięk nie jest po polsku", $store.settings.autoSubs)
            head("Wygląd napisów")
            cycle("Wielkość", AppSettings.subSizes, $store.settings.subSize)
            cycle("Tło", AppSettings.subBgs, $store.settings.subBg)
            cycle("Kolor", AppSettings.subColors, $store.settings.subColor)
            cycle("Położenie", AppSettings.subPoss, $store.settings.subPos)
            SubtitleText(text: "Tak będą wyglądać napisy", s: store.settings).frame(height: 130).frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [Color(hex: "#3B4A5A"), Color(hex: "#8A7A5A")], startPoint: .leading, endPoint: .trailing)))
            note("Wygląd dotyczy napisów pobranych z internetu. Napisy wbudowane w plik rysuje odtwarzacz VLC po swojemu.")
            head("Program TV")
            toggle("Zewnętrzny program TV, gdy dostawca go nie podaje", $store.settings.extEpg)
            note(store.settings.osKey.isEmpty ? "Napisy z internetu: brak klucza OpenSubtitles – wpisz go w ustawieniach z przeglądarki." : "Napisy z internetu: klucz OpenSubtitles wpisany." + (store.settings.osUser.isEmpty ? " Bez konta dzienny limit pobrań jest mały." : ""))
            note(store.settings.omdbKey.isEmpty ? "Ocena IMDb: brak klucza OMDb – wpisz go w ustawieniach z przeglądarki. Ocena Filmweb i polskie opisy działają bez klucza." : "Ocena IMDb: klucz OMDb wpisany.")
            note("Klucze i konta do tych serwisów wpisuje się wygodnie z komputera lub telefonu – dział „Ustawienia z przeglądarki”.")
        case .updates:
            note("Zainstalowana wersja: \(appVersion) (budowanie \(appBuild))")
            Text(upd.status).foregroundStyle(upd.newer ? TV.gold : TV.text2).font(.system(size: 24))
            Button("Sprawdź teraz") { Task { await upd.check() } }.buttonStyle(TVButtonStyle(size: 24))
            note("Automatyczne aktualizacje: w ATVLoadly przy aplikacji BynioTV ustaw źródło")
            Text("github.com/kowalioza/wujatv").font(.system(size: 24, weight: .bold))
        case .web:
            note("Na komputerze lub telefonie w tej samej sieci otwórz:")
            Text("http://\(localIPAddress() ?? "adres-apple-tv"):\(String(LocalServer.shared.port))").font(.system(size: 34, weight: .heavy))
            Text("Kod: \(LocalServer.shared.code)").font(.system(size: 34, weight: .heavy))
            note("Dodasz tam konta, wpiszesz klucze do napisów i ocen, zmienisz ustawienia, uporządkujesz kategorie, zrobisz i wgrasz kopię zapasową, pobierzesz raport. Kod zmienia się po każdym uruchomieniu aplikacji.")
            head("Synchronizacja z komputerem (BynioTV na macOS)")
            note(sync.paired ? "Połączono z \(sync.peer). Konta, ulubione i edycja list są takie same na obu urządzeniach. \(sync.status)" : "Nie połączono. W BynioTV na macOS: Ustawienia → „Przeglądarka, kopia i raport” → wpisz powyższy adres i kod.")
            if sync.paired { Button("Wyłącz synchronizację na Apple TV") { sync.unpair() }.buttonStyle(TVButtonStyle(size: 24)) }
        case .lists:
            note("Ukrywanie, zmiana nazw i kolejność: przycisk „Edytuj listy” w Live TV, Filmach i Serialach.")
            Button("Przywróć domyślne listy tego konta") { resetAsk = true }.buttonStyle(TVButtonStyle(size: 24))
        }
    }

    private func head(_ t: String) -> some View { TVEyebrow(t, color: TV.text3).padding(.top, 14) }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 22)).foregroundStyle(TV.text2) }
    private func row(_ t: String, _ on: Bool) -> some View {
        HStack { Text(t).font(.system(size: 24)); Spacer(); if on { Image(systemName: "checkmark").font(.system(size: 24, weight: .bold)) } }
    }

    /// przycisk przełączający kolejne wartości (OK = następna)
    private func cycle(_ t: String, _ names: [String], _ b: Binding<Int>) -> some View {
        Button { b.wrappedValue = (b.wrappedValue + 1) % names.count } label: {
            HStack { Text(t).font(.system(size: 24)); Spacer(); Text(names[min(max(b.wrappedValue, 0), names.count - 1)]).font(.system(size: 23, weight: .semibold)).modifier(SettingValueStyle()) }
        }
        .buttonStyle(TVRowStyle(radius: 12, padV: 12))
    }

    private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
        Button { b.wrappedValue.toggle() } label: {
            HStack { Text(t).font(.system(size: 24)); Spacer(); Text(b.wrappedValue ? "Włączone" : "Wyłączone").font(.system(size: 23, weight: .semibold)).modifier(SettingValueStyle()) }
        }
        .buttonStyle(TVRowStyle(radius: 12, padV: 12))
    }
}

struct ProfileForm: View {
    let editing: Profile?
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        VStack(spacing: 28) {
            TVBrand(logo: 150, text: 64)
            Text(editing == nil ? "Dodaj konto Xtream" : "Edytuj konto").font(.system(size: 44, weight: .bold)).foregroundStyle(TV.text)
            VStack(spacing: 18) {
                TextField("Nazwa (dowolna)", text: $name)
                TextField("Adres serwera, np. http://serwer.pl:8080", text: $server).textContentType(.URL)
                TextField("Login", text: $user).textContentType(.username)
                SecureField("Hasło", text: $pass).textContentType(.password)
            }
            .frame(width: 900)
            Text("Wygodniej: otwórz w przeglądarce http://\(localIPAddress() ?? "adres-apple-tv"):\(String(LocalServer.shared.port)) i wpisz kod \(LocalServer.shared.code)").font(.system(size: 22)).foregroundStyle(.secondary)
            if let e = err { Text(e).foregroundStyle(T.bad).multilineTextAlignment(.center).frame(width: 1200) }
            HStack(spacing: 30) {
                Button(busy ? "Sprawdzam…" : "Zapisz i zaloguj") { Task { await save() } }.buttonStyle(TVButtonStyle(kind: .primary, size: 26)).disabled(busy || server.isEmpty || user.isEmpty)
                if !store.profiles.isEmpty { Button("Anuluj") { dismiss() }.buttonStyle(TVButtonStyle(size: 24)) }
            }
        }
        .padding(60)
        .onAppear { if let p = editing { name = p.name; server = p.server; user = p.user; pass = p.pass } }
    }

    private func save() async {
        busy = true; err = nil
        var p = editing ?? Profile(name: "", server: "", user: "", pass: "")
        p.name = name.isEmpty ? user : name; p.server = server; p.user = user; p.pass = pass
        do {
            _ = try await Xtream(p: p).login()
            if let i = store.profiles.firstIndex(where: { $0.id == p.id }) { store.profiles[i] = p } else { store.profiles.append(p) }
            Library.shared.reset()
            store.currentId = p.id
            busy = false
            dismiss()
        } catch {
            busy = false
            err = "Nie udało się zalogować: \(error.localizedDescription)"
        }
    }
}

/// Wartość ustawienia: złota, a na białym tle zaznaczonego wiersza – ciemna.
private struct SettingValueStyle: ViewModifier {
    @Environment(\.isFocused) private var focused
    func body(content: Content) -> some View { content.foregroundStyle(focused ? TV.focusText : TV.gold) }
}
