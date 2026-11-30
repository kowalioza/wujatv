import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var upd = Updater.shared
    @ObservedObject var lib = Library.shared
    @State private var edit: Profile?
    @State private var adding = false
    @State private var resetAsk = false

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 30) {
                    card("Konta") {
                        ForEach(store.profiles) { p in
                            Button {
                                if store.currentId != p.id { PlayerModel.shared.stop(); lib.reset(); store.currentId = p.id }
                            } label: {
                                HStack { Text(p.name).font(.system(size: 24, weight: .semibold)); Spacer(); if p.id == store.currentId { Image(systemName: "checkmark.circle.fill") } }
                            }
                            .buttonStyle(CardStyle(selected: p.id == store.currentId, radius: 12, fireWhenSelected: false))
                            .contextMenu {
                                Button("Edytuj") { edit = p }
                                Button("Usuń", role: .destructive) {
                                    store.profiles.removeAll { $0.id == p.id }
                                    if store.currentId == p.id { lib.reset(); store.currentId = store.profiles.first?.id }
                                }
                            }
                        }
                        Text("Przytrzymaj OK na koncie, aby je edytować lub usunąć.").font(.system(size: 19)).foregroundStyle(.tertiary)
                        HStack(spacing: 18) {
                            Button("＋ Dodaj konto") { adding = true }.buttonStyle(PillStyle())
                            Button("↻ Odśwież listy") { Task { await lib.load(force: true) } }.buttonStyle(PillStyle())
                        }
                        if !lib.accountInfo.isEmpty { Text(lib.accountInfo).foregroundStyle(.secondary) }
                    }
                    card("Odtwarzanie") {
                        Text("Opóźnienie / zapas na żywo").font(.system(size: 22, weight: .semibold))
                        ForEach(LatencyMode.allCases) { m in
                            Button { store.settings.latency = m } label: { Text(m.title).font(.system(size: 22)) }
                                .buttonStyle(CardStyle(selected: store.settings.latency == m, radius: 12, padV: 10, fireWhenSelected: false))
                        }
                        Text("Odtwarzacz kanałów na żywo").font(.system(size: 22, weight: .semibold))
                        ForEach([("auto", "Automatyczny – Apple, a VLC dla nietypowych formatów (zalecane)"), ("apple", "Zawsze systemowy Apple"), ("vlc", "Zawsze VLC")], id: \.0) { e in
                            Button { store.settings.engine = e.0 } label: { Text(e.1).font(.system(size: 22)) }
                                .buttonStyle(CardStyle(selected: (store.settings.engine ?? "auto") == e.0, radius: 12, padV: 10, fireWhenSelected: false))
                        }
                        toggle("Usuwanie przeplotu w VLC (1080i/576i)", $store.settings.deinterlace)
                        toggle("Automatyczne zapasowe źródło, gdy kanał się zacina", $store.settings.autoAlt)
                        toggle("Polskie napisy automatycznie, gdy dźwięk nie jest po polsku", $store.settings.autoSubs)
                        toggle("Zewnętrzny program TV, gdy dostawca go nie podaje", $store.settings.extEpg)
                        Text(store.settings.osKey.isEmpty ? "Napisy z internetu: brak klucza OpenSubtitles – wpisz go w ustawieniach z przeglądarki." : "Napisy z internetu: OpenSubtitles skonfigurowane.").font(.system(size: 19)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: 820)
                VStack(alignment: .leading, spacing: 30) {
                    card("Aktualizacje") {
                        Text("Zainstalowana wersja: \(appVersion) (budowanie \(appBuild))").font(.system(size: 22))
                        Text(upd.status).foregroundStyle(upd.newer ? W.accentRubyLight : W.textSecondary).font(.system(size: 22))
                        Button("Sprawdź teraz") { Task { await upd.check() } }.buttonStyle(PillStyle())
                        Text("Automatyczne aktualizacje: w ATVLoadly przy aplikacji WUJA TV ustaw źródło").font(.system(size: 20)).foregroundStyle(.secondary)
                        Text("github.com/kowalioza/wujatv").font(.system(size: 24, weight: .bold))
                        Text("Każda poprawka pojawi się tam jako nowe wydanie, a ATVLoadly wgra ją bez ręcznego pobierania plików.").font(.system(size: 19)).foregroundStyle(.tertiary)
                    }
                    card("Ustawienia z przeglądarki i raport") {
                        Text("Na komputerze lub telefonie w tej samej sieci otwórz:").font(.system(size: 21))
                        Text("http://\(localIPAddress() ?? "adres-apple-tv"):\(LocalServer.shared.port)").font(.system(size: 30, weight: .heavy))
                        Text("Kod: \(LocalServer.shared.code)").font(.system(size: 30, weight: .heavy))
                        Text("Dodasz tam konta (wygodne wpisywanie adresu i hasła), zmienisz ustawienia, zrobisz i wgrasz kopię zapasową, pobierzesz raport. Kod zmienia się po każdym uruchomieniu aplikacji.").font(.system(size: 19)).foregroundStyle(.tertiary)
                    }
                    card("Edycja list") {
                        Text("Ukrywanie, zmiana nazw i kolejność: przycisk „Edytuj listy” w Live TV, Filmach i Serialach.").font(.system(size: 20)).foregroundStyle(.secondary)
                        Button("Przywróć domyślne listy tego konta") { resetAsk = true }.buttonStyle(PillStyle())
                    }
                }
                .frame(maxWidth: 820)
            }
            .padding(.horizontal, W.marginH).padding(.bottom, W.marginV)
        }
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

    private func card<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 32, weight: .heavy))
            c()
        }
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wujaGlass(cornerRadius: 24)
        .focusSection()
    }

    private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
        Button { b.wrappedValue.toggle() } label: {
            HStack { Text(t).font(.system(size: 22)); Spacer(); Text(b.wrappedValue ? "WŁ." : "WYŁ.").font(.system(size: 20, weight: .heavy)).foregroundStyle(b.wrappedValue ? W.ok : W.textTertiary) }
        }
        .buttonStyle(CardStyle(radius: 12, padV: 12))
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
            Image("Logo").resizable().scaledToFit().frame(height: 160)
            Text(editing == nil ? "Dodaj konto Xtream" : "Edytuj konto").font(.system(size: 40, weight: .heavy))
            VStack(spacing: 18) {
                TextField("Nazwa (dowolna)", text: $name)
                TextField("Adres serwera, np. http://serwer.pl:8080", text: $server).textContentType(.URL)
                TextField("Login", text: $user).textContentType(.username)
                SecureField("Hasło", text: $pass).textContentType(.password)
            }
            .frame(width: 900)
            Text("Wygodniej: otwórz w przeglądarce http://\(localIPAddress() ?? "adres-apple-tv"):\(LocalServer.shared.port) i wpisz kod \(LocalServer.shared.code)").font(.system(size: 22)).foregroundStyle(.secondary)
            if let e = err { Text(e).foregroundStyle(T.bad).multilineTextAlignment(.center).frame(width: 1200) }
            HStack(spacing: 30) {
                Button(busy ? "Sprawdzam…" : "Zapisz i zaloguj") { Task { await save() } }.buttonStyle(PillStyle(primary: true)).disabled(busy || server.isEmpty || user.isEmpty)
                if !store.profiles.isEmpty { Button("Anuluj") { dismiss() }.buttonStyle(PillStyle()) }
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
