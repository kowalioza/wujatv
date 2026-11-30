import SwiftUI

// MARK: - Start

struct HomeView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var nav = Nav.shared
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    private var lastChannel: Channel? { store.lastChannel[store.currentId ?? "-"].flatMap { lib.chById[$0] } }
    private var continueMovies: [Movie] {
        store.resume.filter { $0.key.hasPrefix("m") && $0.value > 60 }.compactMap { Int($0.key.dropFirst()).flatMap { lib.movieById[$0] } }
    }
    private var favChannels: [Channel] { (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } } }
    private var recentChannels: [Channel] { (store.recentCh[store.currentId ?? "-"] ?? []).compactMap { lib.chById[$0] } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                hero
                if !favChannels.isEmpty { rail("Ulubione kanały") { ForEach(favChannels) { ch in channelChip(ch, list: favChannels) } } }
                if !recentChannels.isEmpty { rail("Ostatnio oglądane") { ForEach(recentChannels) { ch in channelChip(ch, list: recentChannels) } } }
                if !continueMovies.isEmpty {
                    rail("Kontynuuj oglądanie") {
                        ForEach(continueMovies) { m in
                            Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, progress: 0.5) }.buttonStyle(CardStyle(padH: 10, padV: 10))
                        }
                    }
                }
                if !lib.newMovies.isEmpty {
                    rail("Nowości – filmy") {
                        ForEach(lib.newMovies) { m in
                            Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, fav: store.isFav("vod", String(m.id))) }.buttonStyle(CardStyle(padH: 10, padV: 10))
                        }
                    }
                }
                if !lib.newSeries.isEmpty {
                    rail("Nowości – seriale") {
                        ForEach(lib.newSeries) { s in
                            Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, fav: store.isFav("series", String(s.id))) }.buttonStyle(CardStyle(padH: 10, padV: 10))
                        }
                    }
                }
            }
            .padding(.leading, 40).padding(.vertical, 10)
        }
        .sheet(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .sheet(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 24).fill(LinearGradient(colors: [Color(red: 0.2, green: 0.06, blue: 0.2), T.bg], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(T.border, lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 18) {
                if let ch = lastChannel {
                    Badge("OSTATNIO OGLĄDANY KANAŁ", fire: true)
                    Text(ch.name).font(.system(size: 60, weight: .heavy)).lineLimit(1)
                    HStack(spacing: 20) {
                        Button("▶  OGLĄDAJ") {
                            nav.liveCat = ch.catId
                            nav.section = .live
                            PlayerModel.shared.playLive(ch, in: lib.chByCat[ch.catId] ?? [ch])
                            PlayerModel.shared.fullscreen = true
                        }.buttonStyle(PillStyle(primary: true))
                        Button("LIVE TV") { nav.section = .live }.buttonStyle(PillStyle())
                    }
                } else {
                    Badge("WUJA TV", fire: true)
                    Text("Witaj!").font(.system(size: 60, weight: .heavy))
                    Text(lib.loading ? "Wczytuję listy kanałów…" : "\(lib.channels.count) kanałów · \(lib.movies.count) filmów · \(lib.series.count) seriali").foregroundStyle(T.text2)
                    Button("▶  LIVE TV") { nav.section = .live }.buttonStyle(PillStyle(primary: true))
                }
            }
            .padding(44)
        }
        .frame(height: 380)
        .padding(.trailing, 20)
        .focusSection()
    }

    private func channelChip(_ ch: Channel, list: [Channel]) -> some View {
        Button {
            nav.liveCat = nil
            nav.section = .live
            PlayerModel.shared.playLive(ch, in: list)
        } label: {
            HStack(spacing: 16) {
                Logo(url: ch.icon, name: ch.name).frame(width: 80, height: 54)
                Text(ch.name).font(.system(size: 24, weight: .bold)).lineLimit(1).frame(maxWidth: 280, alignment: .leading)
            }
        }
        .buttonStyle(CardStyle(radius: 14, padH: 14, padV: 12))
    }

    private func rail<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 34, weight: .heavy))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 30) { content() }.padding(.vertical, 24).padding(.horizontal, 6)
            }
        }
        .focusSection()
    }
}

// MARK: - Filmy i seriale (wspólny układ: kategorie | siatka)

struct VodView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var editMode = false
    @State private var shown: [Movie] = []
    @State private var open: Movie?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            TopBar(placeholder: "Szukaj filmu…", query: $q, editMode: $editMode)
            HStack(alignment: .top, spacing: 30) {
                CategoryColumn(sec: "vod", cats: lib.vodCats, counts: lib.vodCounts, total: lib.movies.count, selected: $cat, editMode: editMode).frame(width: 400)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 30), count: 5), spacing: 40) {
                        ForEach(shown) { m in
                            Button { open = m } label: {
                                Poster(title: m.name, icon: m.icon, rating: m.rating, fav: store.isFav("vod", String(m.id)),
                                       progress: progress("m\(m.id)"))
                            }
                            .buttonStyle(CardStyle(padH: 10, padV: 10))
                            .contextMenu { Button(store.isFav("vod", String(m.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("vod", String(m.id)) } }
                        }
                    }
                    .padding(20)
                    if shown.isEmpty && !lib.loading { Text("Brak filmów").foregroundStyle(T.text2).padding(30) }
                }
                .focusSection()
            }
        }
        .sheet(item: $open) { m in MovieDetail(m: m).environmentObject(store) }
        .task(id: "\(cat)|\(q)|\(lib.movies.count)|\(store.editsVersion)") { await rebuild() }
    }

    private func progress(_ k: String) -> Double { (store.resume[k] ?? 0) > 60 ? 0.5 : 0 }

    private func rebuild() async {
        let hc = store.edit(store.editKey("vod", "cats")).hidden
        let base: [Movie]
        switch cat {
        case "*all": base = lib.movies
        case "*fav": base = (store.favs[store.key("vod")] ?? []).compactMap { Int($0).flatMap { lib.movieById[$0] } }
        default: base = lib.moviesByCat[cat] ?? []
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces)), c = cat
        let r: [Movie] = await Task.detached(priority: .userInitiated) {
            var l = base
            if c == "*all" && !hc.isEmpty { l = l.filter { !hc.contains($0.catId) } }
            if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
            return l
        }.value
        if !Task.isCancelled { let cut = Array(r.prefix(1200)); if cut != shown { shown = cut } }
    }
}

struct SeriesView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var editMode = false
    @State private var shown: [Series] = []
    @State private var open: Series?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            TopBar(placeholder: "Szukaj serialu…", query: $q, editMode: $editMode)
            HStack(alignment: .top, spacing: 30) {
                CategoryColumn(sec: "series", cats: lib.seriesCats, counts: lib.seriesCounts, total: lib.series.count, selected: $cat, editMode: editMode).frame(width: 400)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 30), count: 5), spacing: 40) {
                        ForEach(shown) { s in
                            Button { open = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, fav: store.isFav("series", String(s.id))) }
                                .buttonStyle(CardStyle(padH: 10, padV: 10))
                                .contextMenu { Button(store.isFav("series", String(s.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("series", String(s.id)) } }
                        }
                    }
                    .padding(20)
                    if shown.isEmpty && !lib.loading { Text("Brak seriali").foregroundStyle(T.text2).padding(30) }
                }
                .focusSection()
            }
        }
        .sheet(item: $open) { s in SeriesDetail(s: s).environmentObject(store) }
        .task(id: "\(cat)|\(q)|\(lib.series.count)|\(store.editsVersion)") { await rebuild() }
    }

    private func rebuild() async {
        let hc = store.edit(store.editKey("series", "cats")).hidden
        let base: [Series]
        switch cat {
        case "*all": base = lib.series
        case "*fav": let f = Set(store.favs[store.key("series")] ?? []); base = lib.series.filter { f.contains(String($0.id)) }
        default: base = lib.seriesByCat[cat] ?? []
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces)), c = cat
        let r: [Series] = await Task.detached(priority: .userInitiated) {
            var l = base
            if c == "*all" && !hc.isEmpty { l = l.filter { !hc.contains($0.catId) } }
            if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
            return l
        }.value
        if !Task.isCancelled { let cut = Array(r.prefix(1200)); if cut != shown { shown = cut } }
    }
}

// MARK: - Szczegóły filmu

struct MovieDetail: View {
    let m: Movie
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var info = VodInfo()

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            T.bg.ignoresSafeArea()
            if let b = info.backdrop { CachedImage(url: b, maxPixel: 1920, fill: true).opacity(0.35).ignoresSafeArea() }
            LinearGradient(colors: [T.bg.opacity(0.2), T.bg], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            HStack(alignment: .bottom, spacing: 50) {
                Poster(title: m.name, icon: m.icon, rating: m.rating)
                VStack(alignment: .leading, spacing: 18) {
                    Badge("FILM" + (info.genre.isEmpty ? "" : " · " + info.genre.uppercased()), fire: true)
                    Text(m.name).font(.system(size: 54, weight: .heavy)).lineLimit(2)
                    Text([info.year, info.duration].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(T.text2)
                    if !info.plot.isEmpty { Text(info.plot).font(.system(size: 24)).foregroundStyle(T.text2).lineLimit(5) }
                    if !info.director.isEmpty { Text("Reżyseria: \(info.director)").font(.system(size: 21)).foregroundStyle(T.muted).lineLimit(1) }
                    if !info.cast.isEmpty { Text("Obsada: \(info.cast)").font(.system(size: 21)).foregroundStyle(T.muted).lineLimit(2) }
                    HStack(spacing: 22) {
                        let r = store.resume["m\(m.id)"] ?? 0
                        if r > 60 {
                            Button("▶  WZNÓW OD \(Int(r) / 60) MIN") { play(resume: true) }.buttonStyle(PillStyle(primary: true))
                            Button("OD POCZĄTKU") { play(resume: false) }.buttonStyle(PillStyle())
                        } else {
                            Button("▶  ODTWÓRZ") { play(resume: false) }.buttonStyle(PillStyle(primary: true))
                        }
                        Button(store.isFav("vod", String(m.id)) ? "♥  W ULUBIONYCH" : "＋  ULUBIONE") { store.toggleFav("vod", String(m.id)) }.buttonStyle(PillStyle())
                    }
                    .padding(.top, 10)
                }
            }
            .padding(80)
        }
        .task { if let p = store.profile { info = await Xtream(p: p).vodInfo(m.id) } }
    }

    private func play(resume: Bool) {
        guard let p = store.profile else { return }
        if !resume { store.resume["m\(m.id)"] = 0 }
        dismiss()
        PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)")
    }
}

// MARK: - Szczegóły serialu

struct SeriesDetail: View {
    let s: Series
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var eps: [Episode] = []
    @State private var season = 1
    @State private var loading = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            T.bg.ignoresSafeArea()
            HStack(alignment: .top, spacing: 50) {
                VStack(alignment: .leading, spacing: 20) {
                    Poster(title: s.name, icon: s.icon, rating: s.rating)
                    Button(store.isFav("series", String(s.id)) ? "♥  W ULUBIONYCH" : "＋  ULUBIONE") { store.toggleFav("series", String(s.id)) }.buttonStyle(PillStyle())
                }
                VStack(alignment: .leading, spacing: 20) {
                    Text(s.name).font(.system(size: 50, weight: .heavy)).lineLimit(2)
                    if let p = s.plot { Text(p).font(.system(size: 22)).foregroundStyle(T.text2).lineLimit(3) }
                    if loading { ProgressView() }
                    let seasons = Array(Set(eps.map { $0.season })).sorted()
                    if seasons.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                ForEach(seasons, id: \.self) { n in
                                    Button("Sezon \(n)") { season = n }.buttonStyle(CardStyle(selected: n == season, radius: 12, padH: 20, padV: 10))
                                }
                            }.padding(10)
                        }
                        .focusSection()
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(eps.filter { $0.season == season || seasons.count <= 1 }) { e in
                                Button { play(e) } label: {
                                    HStack(spacing: 18) {
                                        Text("\(e.num)").font(.system(size: 24, weight: .heavy)).foregroundStyle(T.fireEnd).frame(width: 50)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(e.title).font(.system(size: 24, weight: .semibold)).lineLimit(1)
                                            if let p = e.plot { Text(p).font(.system(size: 19)).foregroundStyle(T.text2).lineLimit(1) }
                                        }
                                        Spacer()
                                        if (store.resume["e\(e.id)"] ?? 0) > 60 { Badge("wznów") }
                                    }
                                }
                                .buttonStyle(CardStyle(radius: 12, padH: 18, padV: 12))
                            }
                        }
                        .padding(10)
                    }
                    .focusSection()
                }
            }
            .padding(70)
        }
        .task {
            guard let p = store.profile else { return }
            eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
            season = eps.first?.season ?? 1
            loading = false
        }
    }

    private func play(_ e: Episode) {
        guard let p = store.profile else { return }
        dismiss()
        PlayerModel.shared.playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)")
    }
}

// MARK: - Ulubione

struct FavsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var nav = Nav.shared
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    var body: some View {
        let chans = (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } }
        let movies = (store.favs[store.key("vod")] ?? []).compactMap { Int($0).flatMap { lib.movieById[$0] } }
        let fs = Set(store.favs[store.key("series")] ?? [])
        let series = fs.isEmpty ? [] : lib.series.filter { fs.contains(String($0.id)) }
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text("Ulubione").font(.system(size: 48, weight: .heavy))
                section("Kanały", empty: chans.isEmpty) {
                    ForEach(chans) { ch in
                        Button { nav.section = .live; PlayerModel.shared.playLive(ch, in: chans) } label: {
                            HStack(spacing: 16) {
                                Logo(url: ch.icon, name: ch.name).frame(width: 80, height: 54)
                                Text(ch.name).font(.system(size: 24, weight: .bold)).lineLimit(1).frame(maxWidth: 280, alignment: .leading)
                            }
                        }
                        .buttonStyle(CardStyle(radius: 14, padH: 14, padV: 12))
                        .contextMenu { Button("Usuń z ulubionych") { store.toggleFav("live", String(ch.id)) } }
                    }
                }
                section("Filmy", empty: movies.isEmpty) {
                    ForEach(movies) { m in
                        Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, fav: true) }.buttonStyle(CardStyle(padH: 10, padV: 10))
                    }
                }
                section("Seriale", empty: series.isEmpty) {
                    ForEach(series) { s in
                        Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, fav: true) }.buttonStyle(CardStyle(padH: 10, padV: 10))
                    }
                }
            }
            .padding(.leading, 40)
        }
        .sheet(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .sheet(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
    }

    private func section<C: View>(_ title: String, empty: Bool, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 32, weight: .heavy))
            if empty {
                Text("Brak – przytrzymaj OK na pozycji i wybierz „Dodaj do ulubionych”.").foregroundStyle(T.text2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { LazyHStack(spacing: 30) { content() }.padding(.vertical, 24).padding(.horizontal, 6) }
            }
        }
        .focusSection()
    }
}
