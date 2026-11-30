import SwiftUI

let accent = Color(red: 1.0, green: 0.42, blue: 0.10)

func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL")) }

// MARK: - Główny widok

struct RootView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var player = PlayerModel.shared
    @ObservedObject var upd = Updater.shared
    @State private var showUpd = false

    var body: some View {
        Group {
            if store.profile == nil {
                ProfileForm(editing: nil)
            } else {
                TabView {
                    LiveView().tabItem { Text("Live TV") }
                    VodView().tabItem { Text("Filmy") }
                    SeriesView().tabItem { Text("Seriale") }
                    FavsView().tabItem { Text("Ulubione") }
                    SettingsView().tabItem { Text("Ustawienia") }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { player.kind != .none }, set: { if !$0 { player.stop() } })) {
            PlayerScreen().environmentObject(store)
        }
        .task(id: store.currentId) { await lib.load() }
        .task {
            await upd.check()
            if upd.newer, let v = upd.latest, store.settings.updSeen != v { store.settings.updSeen = v; showUpd = true }
        }
        .alert("Dostępna nowa wersja \(upd.latest ?? "")", isPresented: $showUpd) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((upd.notes.map { "• " + $0 }.joined(separator: "\n")) + "\n\nZainstaluj ją przez ATVLoadly (plik WujaTV.ipa z GitHuba). Konta i ustawienia zostaną.")
        }
    }
}

// MARK: - Kolumna kategorii (wspólna dla Live, Filmów i Seriali)

struct CategoryColumn: View {
    let sec: String
    let cats: [Category]
    let counts: [String: Int]
    let total: Int
    @Binding var selected: String
    @EnvironmentObject var store: Store
    @State private var query = ""

    private var rows: [Category] {
        let fixed = [Category(id: "*fav", name: "★ Ulubione"), Category(id: "*all", name: "Wszystkie")]
        let pins = store.pins[store.key(sec)] ?? []
        let byId = Dictionary(cats.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pinned = pins.compactMap { byId[$0] }
        let rest = cats.filter { !pins.contains($0.id) }
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        let list = pinned + rest
        return fixed + (q.isEmpty ? list : list.filter { fold($0.name).contains(q) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Szukaj kategorii…", text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(rows) { c in
                        Button { selected = c.id; if !c.id.hasPrefix("*") { store.touchCat(sec, c.id) } } label: {
                            HStack {
                                if store.isPinned(sec, c.id) { Text("📌").font(.caption) }
                                Text(c.name).lineLimit(1)
                                Spacer()
                                if let n = c.id == "*all" ? total : counts[c.id], n > 0 { Text("\(n)").font(.caption).foregroundStyle(.secondary) }
                            }
                            .padding(.vertical, 6)
                            .foregroundStyle(selected == c.id ? accent : .primary)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !c.id.hasPrefix("*") {
                                Button(store.isPinned(sec, c.id) ? "Odepnij" : "Przypnij na górę") { store.togglePin(sec, c.id) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }
}

// MARK: - Telewizja na żywo

struct LiveView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""

    private var shown: [Channel] {
        var l: [Channel]
        switch cat {
        case "*all": l = lib.channels
        case "*fav": let f = store.favs[store.key("live")] ?? []; l = lib.channels.filter { f.contains(String($0.id)) }
        default: l = lib.channels.filter { $0.catId == cat }
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
        return l
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            CategoryColumn(sec: "live", cats: lib.liveCats, counts: lib.liveCounts, total: lib.channels.count, selected: $cat)
                .frame(width: 520)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    TextField("Szukaj kanału…", text: $q)
                    if lib.loading { ProgressView() }
                }
                if let e = lib.error {
                    Text("Nie udało się wczytać list: \(e)").foregroundStyle(.red)
                    Button("Spróbuj ponownie") { Task { await lib.load(force: true) } }
                }
                let list = shown
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(list) { ch in ChannelRow(ch: ch, list: list) }
                    }
                    .padding(20)
                }
            }
        }
        .padding(.horizontal, 60)
    }
}

struct ChannelRow: View {
    let ch: Channel
    let list: [Channel]
    @EnvironmentObject var store: Store

    var body: some View {
        Button { PlayerModel.shared.playLive(ch, in: list) } label: {
            HStack(spacing: 24) {
                Logo(url: ch.icon, name: ch.name).frame(width: 110, height: 66)
                Text(ch.name).lineLimit(1)
                Spacer()
                QualityDot(level: store.qLevel(ch.key))
                if store.isFav("live", String(ch.id)) { Text("★").foregroundStyle(accent) }
            }
            .padding(.horizontal, 10)
        }
        .contextMenu {
            Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
        }
    }
}

struct QualityDot: View {
    let level: Int
    var body: some View {
        if level > 0 {
            Circle().fill(level == 1 ? Color.green : level == 2 ? Color.yellow : Color.red).frame(width: 14, height: 14)
        }
    }
}

struct Logo: View {
    let url: String?
    let name: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08))
            if let u = url, let url = URL(string: u) {
                AsyncImage(url: url) { img in img.resizable().scaledToFit().padding(6) } placeholder: { initials }
            } else { initials }
        }
    }
    private var initials: some View {
        Text(name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased())
            .font(.headline).foregroundStyle(.secondary)
    }
}

// MARK: - Filmy

struct VodView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    private var counts: [String: Int] { Dictionary(lib.movies.map { ($0.catId, 1) }, uniquingKeysWith: +) }
    private var shown: [Movie] {
        var l: [Movie]
        switch cat {
        case "*all": l = lib.movies
        case "*fav": let f = store.favs[store.key("vod")] ?? []; l = lib.movies.filter { f.contains(String($0.id)) }
        default: l = lib.movies.filter { $0.catId == cat }
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
        return l
    }
    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            CategoryColumn(sec: "vod", cats: lib.vodCats, counts: counts, total: lib.movies.count, selected: $cat).frame(width: 460)
            VStack(alignment: .leading) {
                TextField("Szukaj filmu…", text: $q)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(250), spacing: 40), count: 4), spacing: 50) {
                        ForEach(shown) { m in
                            PosterButton(title: m.name, icon: m.icon, fav: store.isFav("vod", String(m.id)),
                                         progress: Store.shared.resume["m\(m.id)"] ?? 0) {
                                guard let p = store.profile else { return }
                                PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)")
                            }
                            .contextMenu {
                                Button(store.isFav("vod", String(m.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("vod", String(m.id)) }
                                Button("Odtwórz od początku") { Store.shared.resume["m\(m.id)"] = 0 }
                            }
                        }
                    }
                    .padding(30)
                }
            }
        }
        .padding(.horizontal, 60)
    }
}

struct PosterButton: View {
    let title: String
    let icon: String?
    let fav: Bool
    var progress: Double = 0
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let u = icon, let url = URL(string: u) {
                            AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                        } else { Color.white.opacity(0.08).overlay(Text(title).font(.caption).padding()) }
                    }
                    .frame(width: 250, height: 370).clipped()
                    if fav { Text("★").foregroundStyle(accent).padding(10) }
                }
                if progress > 60 { Text("wznów").font(.caption2).foregroundStyle(accent) }
                Text(title).font(.caption).lineLimit(2).frame(width: 250)
            }
        }
        .buttonStyle(.card)
    }
}

// MARK: - Seriale

struct SeriesView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var open: Series?
    private var counts: [String: Int] { Dictionary(lib.series.map { ($0.catId, 1) }, uniquingKeysWith: +) }
    private var shown: [Series] {
        var l: [Series]
        switch cat {
        case "*all": l = lib.series
        case "*fav": let f = store.favs[store.key("series")] ?? []; l = lib.series.filter { f.contains(String($0.id)) }
        default: l = lib.series.filter { $0.catId == cat }
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
        return l
    }
    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            CategoryColumn(sec: "series", cats: lib.seriesCats, counts: counts, total: lib.series.count, selected: $cat).frame(width: 460)
            VStack(alignment: .leading) {
                TextField("Szukaj serialu…", text: $q)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(250), spacing: 40), count: 4), spacing: 50) {
                        ForEach(shown) { s in
                            PosterButton(title: s.name, icon: s.icon, fav: store.isFav("series", String(s.id))) { open = s }
                                .contextMenu {
                                    Button(store.isFav("series", String(s.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("series", String(s.id)) }
                                }
                        }
                    }
                    .padding(30)
                }
            }
        }
        .padding(.horizontal, 60)
        .sheet(item: $open) { s in SeriesDetail(s: s).environmentObject(store) }
    }
}

struct SeriesDetail: View {
    let s: Series
    @EnvironmentObject var store: Store
    @State private var eps: [Episode] = []
    @State private var season = 1
    @State private var loading = true
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(s.name).font(.title2).bold()
            if let p = s.plot { Text(p).font(.callout).foregroundStyle(.secondary).lineLimit(3) }
            if loading { ProgressView() }
            let seasons = Array(Set(eps.map { $0.season })).sorted()
            if seasons.count > 1 {
                ScrollView(.horizontal) {
                    HStack { ForEach(seasons, id: \.self) { n in Button("Sezon \(n)") { season = n }.foregroundStyle(n == season ? accent : .primary) } }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(eps.filter { $0.season == season || seasons.count <= 1 }) { e in
                        Button {
                            guard let p = store.profile else { return }
                            PlayerModel.shared.playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)")
                        } label: {
                            HStack {
                                Text("\(e.num).").foregroundStyle(.secondary)
                                Text(e.title).lineLimit(1)
                                Spacer()
                                if (Store.shared.resume["e\(e.id)"] ?? 0) > 60 { Text("wznów").font(.caption).foregroundStyle(accent) }
                            }
                        }
                    }
                }
            }
        }
        .padding(60)
        .task {
            guard let p = store.profile else { return }
            eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
            season = eps.first?.season ?? 1
            loading = false
        }
    }
}

// MARK: - Ulubione

struct FavsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    var body: some View {
        let fl = store.favs[store.key("live")] ?? []
        let chans = lib.channels.filter { fl.contains(String($0.id)) }
        let fm = store.favs[store.key("vod")] ?? []
        let movies = lib.movies.filter { fm.contains(String($0.id)) }
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("Kanały").font(.title3)
                if chans.isEmpty { Text("Brak – przytrzymaj przycisk na kanale i wybierz „Dodaj do ulubionych”.").foregroundStyle(.secondary) }
                LazyVStack(spacing: 8) { ForEach(chans) { ChannelRow(ch: $0, list: chans) } }
                if !movies.isEmpty {
                    Text("Filmy").font(.title3)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 40) {
                            ForEach(movies) { m in
                                PosterButton(title: m.name, icon: m.icon, fav: true) {
                                    guard let p = store.profile else { return }
                                    PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)")
                                }
                            }
                        }.padding(30)
                    }
                }
            }
            .padding(60)
        }
    }
}

// MARK: - Ustawienia

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var upd = Updater.shared
    @ObservedObject var lib = Library.shared
    @State private var edit: Profile?
    @State private var adding = false

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            Form {
                Section("Konta") {
                    ForEach(store.profiles) { p in
                        Button {
                            if store.currentId != p.id { lib.reset(); store.currentId = p.id }
                        } label: {
                            HStack { Text(p.name); Spacer(); if p.id == store.currentId { Text("✓").foregroundStyle(accent) } }
                        }
                        .contextMenu {
                            Button("Edytuj") { edit = p }
                            Button("Usuń", role: .destructive) {
                                store.profiles.removeAll { $0.id == p.id }
                                if store.currentId == p.id { lib.reset(); store.currentId = store.profiles.first?.id }
                            }
                        }
                    }
                    Button("Dodaj konto") { adding = true }
                    if !lib.accountInfo.isEmpty { Text(lib.accountInfo).foregroundStyle(.secondary) }
                    Button("Odśwież listy kanałów") { Task { await lib.load(force: true) } }
                }
                Section("Odtwarzanie") {
                    Picker("Opóźnienie / zapas", selection: $store.settings.latency) {
                        ForEach(LatencyMode.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Usuwanie przeplotu (kanały 1080i/576i, płynne 50 kl./s)", isOn: $store.settings.deinterlace)
                    Toggle("Automatyczne zapasowe źródło, gdy kanał się zacina", isOn: $store.settings.autoAlt)
                }
            }
            Form {
                Section("Aktualizacje") {
                    Text("Wersja: \(appVersion) (budowanie \(appBuild))")
                    Text(upd.status).foregroundStyle(upd.newer ? accent : .secondary)
                    Button("Sprawdź aktualizacje") { Task { await upd.check() } }
                }
                Section("Raport") {
                    Text("Na komputerze w tej samej sieci otwórz w przeglądarce:")
                    Text("http://\(localIPAddress() ?? "adres-apple-tv"):\(LocalServer.shared.port)").font(.title3).foregroundStyle(accent)
                    Text("Pobierzesz tam raport (dziennik i stan odtwarzacza) oraz próbkę ostatniego kanału. Loginy i hasła są zamaskowane.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(60)
        .sheet(item: $edit) { p in ProfileForm(editing: p).environmentObject(store) }
        .sheet(isPresented: $adding) { ProfileForm(editing: nil).environmentObject(store) }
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
        VStack(spacing: 30) {
            Image("Logo").resizable().scaledToFit().frame(height: 220)
            Text(editing == nil ? "Dodaj konto Xtream" : "Edytuj konto").font(.title2)
            VStack(spacing: 20) {
                TextField("Nazwa (dowolna)", text: $name)
                TextField("Adres serwera, np. http://serwer.pl:8080", text: $server).textContentType(.URL)
                TextField("Login", text: $user).textContentType(.username)
                SecureField("Hasło", text: $pass).textContentType(.password)
            }
            .frame(width: 900)
            if let e = err { Text(e).foregroundStyle(.red) }
            HStack(spacing: 40) {
                Button(busy ? "Sprawdzam…" : "Zapisz i zaloguj") { Task { await save() } }.disabled(busy || server.isEmpty || user.isEmpty)
                if !store.profiles.isEmpty { Button("Anuluj") { dismiss() } }
            }
        }
        .padding(60)
        .onAppear {
            if let p = editing { name = p.name; server = p.server; user = p.user; pass = p.pass }
        }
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
