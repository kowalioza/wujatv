import SwiftUI

// MARK: - Start

/// Półka pozioma: karty nie są obcinane przy powiększeniu (scrollClipDisabled).
struct Shelf<C: View>: View {
    let title: String
    @ViewBuilder var content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 36, weight: .bold)).padding(.leading, W.marginH)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 36) { content() }.padding(.horizontal, W.marginH).padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// Karta 16:9 („Kontynuuj oglądanie”, kanały).
struct WideCard: View {
    let title: String
    let image: String?
    var subtitle: String? = nil
    var progress: Double = 0
    var logoStyle = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottom) {
                ZStack {
                    LinearGradient(colors: [Color(hex: "#2A2B33"), Color(hex: "#1A1B22")], startPoint: .top, endPoint: .bottom)
                    if logoStyle {
                        Logo(url: image, name: title, inset: 0.2, radius: 0)
                    } else {
                        Text(title).font(.system(size: 24, weight: .semibold)).foregroundStyle(W.textSecondary).padding(16)
                        if let u = image, !u.isEmpty { CachedImage(url: u, maxPixel: 700, fill: true) }
                    }
                }
                .frame(width: 400, height: 225).clipped()
                if progress > 0 { ThinProgress(value: progress).padding(.horizontal, 16).padding(.bottom, 12) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(W.glassSpecularBorder, lineWidth: 1))
            Text(title).font(.system(size: 24, weight: .medium)).lineLimit(1).frame(width: 400, alignment: .leading)
            if let s = subtitle { Text(s).font(.system(size: 20)).foregroundStyle(W.textSecondary).lineLimit(1).frame(width: 400, alignment: .leading) }
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var nav = Nav.shared
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @State private var heroInfo = VodInfo()

    private var lastChannel: Channel? { store.lastChannel[store.currentId ?? "-"].flatMap { lib.chById[$0] } }
    private var continueMovies: [Movie] {
        store.resume.filter { $0.key.hasPrefix("m") && $0.value > 60 }.compactMap { Int($0.key.dropFirst()).flatMap { lib.movieById[$0] } }
    }
    private var favChannels: [Channel] { (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } } }
    private var recentChannels: [Channel] { (store.recentCh[store.currentId ?? "-"] ?? []).compactMap { lib.chById[$0] } }
    private var heroMovie: Movie? { continueMovies.first ?? lib.newMovies.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                hero
                if !continueMovies.isEmpty {
                    Shelf(title: "Kontynuuj oglądanie") {
                        ForEach(continueMovies) { m in
                            Button { movieOpen = m } label: { WideCard(title: m.name, image: m.icon, progress: store.progress("m\(m.id)")) }.buttonStyle(LiftStyle())
                        }
                    }
                }
                if !favChannels.isEmpty { Shelf(title: "Ulubione kanały") { ForEach(favChannels) { channelCard($0, list: favChannels) } } }
                if !recentChannels.isEmpty { Shelf(title: "Ostatnio oglądane kanały") { ForEach(recentChannels) { channelCard($0, list: recentChannels) } } }
                if !lib.newMovies.isEmpty {
                    Shelf(title: "Nowości – filmy") {
                        ForEach(lib.newMovies) { m in
                            Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m", fav: store.isFav("vod", String(m.id))) }.buttonStyle(LiftStyle())
                        }
                    }
                }
                if !lib.newSeries.isEmpty {
                    Shelf(title: "Nowości – seriale") {
                        ForEach(lib.newSeries) { s in
                            Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s", fav: store.isFav("series", String(s.id))) }.buttonStyle(LiftStyle())
                        }
                    }
                }
            }
            .padding(.bottom, W.marginV)
        }
        .sheet(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .sheet(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task(id: heroMovie?.id) {
            heroInfo = VodInfo()
            if let m = heroMovie, let p = store.profile { heroInfo = await Xtream(p: p).vodInfo(m.id) }
        }
    }

    /// Hero na całą szerokość, wchodzi pod górny pasek; tło z prawdziwej grafiki filmu, jeśli dostawca ją podaje.
    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let m = heroMovie {
                    CachedImage(url: heroInfo.backdrop ?? m.icon, maxPixel: 1920, fill: true)
                        .frame(maxWidth: .infinity).frame(height: 760).clipped()
                        .blur(radius: heroInfo.backdrop == nil ? 40 : 0).opacity(0.75)
                } else { Color.clear.frame(height: 760) }
            }
            LinearGradient(stops: [.init(color: W.canvasTop.opacity(0.75), location: 0), .init(color: .clear, location: 0.3), .init(color: W.canvasTop.opacity(0.6), location: 0.7), .init(color: W.canvasTop, location: 1)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [W.canvasTop.opacity(0.85), .clear], startPoint: .leading, endPoint: .center)
            VStack(alignment: .leading, spacing: 18) {
                if let m = heroMovie {
                    let r = store.resume["m\(m.id)"] ?? 0
                    RubyLabel(r > 60 ? "Kontynuuj oglądanie" : "Nowość")
                    Text(m.name).font(.system(size: 76, weight: .heavy)).lineLimit(2).frame(maxWidth: 1100, alignment: .leading)
                    HStack(spacing: 14) {
                        if let rt = m.rating, let v = Double(rt), v > 0 { Badge("★ " + String(format: "%.1f", v)) }
                        if !heroInfo.year.isEmpty { Badge(heroInfo.year) }
                        if !heroInfo.genre.isEmpty { Text(heroInfo.genre).lineLimit(1) }
                        if !heroInfo.duration.isEmpty { Text(heroInfo.duration).monospacedDigit() }
                    }
                    .font(.system(size: 26)).foregroundStyle(W.textSecondary)
                    HStack(spacing: 20) {
                        Button {
                            guard let p = store.profile else { return }
                            PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)", image: m.icon)
                        } label: { Label(r > 60 ? "Wznów" : "Odtwórz", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                        Button { store.toggleFav("vod", String(m.id)) } label: {
                            Label("Moja lista", systemImage: store.isFav("vod", String(m.id)) ? "checkmark" : "plus")
                        }.buttonStyle(PillStyle())
                        if let ch = lastChannel {
                            Button {
                                nav.liveCat = ch.catId; nav.section = .live
                                PlayerModel.shared.playLive(ch, in: lib.chByCat[ch.catId] ?? [ch]); PlayerModel.shared.fullscreen = true
                            } label: { Label(ch.name, systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(PillStyle())
                        }
                    }
                    .padding(.top, 8)
                } else if let ch = lastChannel {
                    RubyLabel("Ostatnio oglądany kanał")
                    Text(ch.name).font(.system(size: 76, weight: .heavy)).lineLimit(1)
                    Button {
                        nav.liveCat = ch.catId; nav.section = .live
                        PlayerModel.shared.playLive(ch, in: lib.chByCat[ch.catId] ?? [ch]); PlayerModel.shared.fullscreen = true
                    } label: { Label("Oglądaj", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                } else {
                    RubyLabel("BynioTV")
                    Text(lib.loading ? "Wczytuję listy…" : "Witaj").font(.system(size: 76, weight: .heavy))
                    Button { nav.section = .live } label: { Label("Live TV", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                }
            }
            .padding(.leading, W.marginH).padding(.bottom, 50)
        }
        .frame(height: 760)
        .focusSection()
    }

    private func channelCard(_ ch: Channel, list: [Channel]) -> some View {
        Button {
            nav.liveCat = nil; nav.section = .live
            PlayerModel.shared.playLive(ch, in: list)
        } label: { WideCard(title: ch.name, image: ch.icon, logoStyle: true) }
        .buttonStyle(LiftStyle())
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
        VStack(alignment: .leading, spacing: 20) {
            SectionBar(placeholder: "Szukaj filmu…", query: $q, editMode: $editMode)
            HStack(alignment: .top, spacing: 30) {
                CategoryColumn(sec: "vod", cats: lib.vodCats, counts: lib.vodCounts, total: lib.movies.count, selected: $cat, editMode: editMode).frame(width: 420)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 280), spacing: 40)], spacing: 44) {
                        ForEach(shown) { m in
                            Button { open = m } label: {
                                Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m", fav: store.isFav("vod", String(m.id)),
                                       progress: progress("m\(m.id)"))
                            }
                            .buttonStyle(LiftStyle())
                            .contextMenu { Button(store.isFav("vod", String(m.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("vod", String(m.id)) } }
                        }
                    }
                    .padding(26)
                    if shown.isEmpty { if lib.loading { ProgressView().padding(40) } else { EmptyState(icon: "film", text: "Brak filmów") } }
                }
                .focusSection()
            }
        }
        .padding(.horizontal, W.marginH - 20)
        .sheet(item: $open) { m in MovieDetail(m: m).environmentObject(store) }
        .task(id: "\(cat)|\(q)|\(lib.movies.count)|\(store.editsVersion)") { await rebuild() }
    }

    private func progress(_ k: String) -> Double { store.progress(k) }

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
        VStack(alignment: .leading, spacing: 20) {
            SectionBar(placeholder: "Szukaj serialu…", query: $q, editMode: $editMode)
            HStack(alignment: .top, spacing: 30) {
                CategoryColumn(sec: "series", cats: lib.seriesCats, counts: lib.seriesCounts, total: lib.series.count, selected: $cat, editMode: editMode).frame(width: 420)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 280), spacing: 40)], spacing: 44) {
                        ForEach(shown) { s in
                            Button { open = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s", fav: store.isFav("series", String(s.id))) }
                                .buttonStyle(LiftStyle())
                                .contextMenu { Button(store.isFav("series", String(s.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("series", String(s.id)) } }
                        }
                    }
                    .padding(26)
                    if shown.isEmpty { if lib.loading { ProgressView().padding(40) } else { EmptyState(icon: "rectangle.stack", text: "Brak seriali") } }
                }
                .focusSection()
            }
        }
        .padding(.horizontal, W.marginH - 20)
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

/// Oceny: Filmweb i IMDb (gdy dostępne), w ostateczności ocena od dostawcy.
struct RatingsRow: View {
    let ext: ExtMeta
    let provider: String?
    var body: some View {
        HStack(spacing: 14) {
            ForEach(ext.chips(provider: provider), id: \.0) { c in RatingChip(source: c.0, value: c.1) }
        }
    }
}

// MARK: - Szczegóły filmu

struct MovieDetail: View {
    let m: Movie
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var info = VodInfo()
    @State private var ext = ExtMeta()

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            W.canvasTop.ignoresSafeArea()
            if let b = info.backdrop { CachedImage(url: b, maxPixel: 1920, fill: true).opacity(0.4).ignoresSafeArea() }
            LinearGradient(colors: [W.canvasTop.opacity(0.2), W.canvasTop], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            HStack(alignment: .bottom, spacing: 56) {
                Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m", width: 300, chips: ext.chips(provider: m.rating))
                VStack(alignment: .leading, spacing: 18) {
                    RubyLabel(info.genre.isEmpty ? "Film" : "Film · " + info.genre)
                    Text(m.name).font(.system(size: 58, weight: .heavy)).lineLimit(2)
                    Text([info.year, info.duration].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 26)).monospacedDigit().foregroundStyle(W.textSecondary)
                    RatingsRow(ext: ext, provider: m.rating)
                    if let p = ext.plot ?? (info.plot.isEmpty ? nil : info.plot) { Text(p).font(.system(size: 26)).foregroundStyle(W.textSecondary).lineLimit(6) }
                    if !info.director.isEmpty { Text("Reżyseria: \(info.director)").font(.system(size: 22)).foregroundStyle(W.textTertiary).lineLimit(1) }
                    if !info.cast.isEmpty { Text("Obsada: \(info.cast)").font(.system(size: 22)).foregroundStyle(W.textTertiary).lineLimit(2) }
                    HStack(spacing: 22) {
                        let r = store.resume["m\(m.id)"] ?? 0
                        if r > 60 {
                            Button { play(resume: true) } label: { Label("Wznów od \(Int(r) / 60) min", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                            Button { play(resume: false) } label: { Label("Od początku", systemImage: "arrow.counterclockwise") }.buttonStyle(PillStyle())
                        } else {
                            Button { play(resume: false) } label: { Label("Odtwórz", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                        }
                        Button { store.toggleFav("vod", String(m.id)) } label: {
                            Label("Moja lista", systemImage: store.isFav("vod", String(m.id)) ? "checkmark" : "plus")
                        }.buttonStyle(PillStyle())
                    }
                    .padding(.top, 10)
                }
            }
            .padding(W.marginH)
        }
        .task { if let p = store.profile { info = await Xtream(p: p).vodInfo(m.id) } }
        .task { ext = await MetaService.shared.get(name: m.name, series: false, omdbKey: store.settings.omdbKey) }
    }

    private func play(resume: Bool) {
        guard let p = store.profile else { return }
        if !resume { store.resume["m\(m.id)"] = 0 }
        dismiss()
        PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)", image: m.icon)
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
    @State private var ext = ExtMeta()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Backdrop()
            HStack(alignment: .top, spacing: 56) {
                VStack(alignment: .leading, spacing: 24) {
                    Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s", width: 300, chips: ext.chips(provider: s.rating))
                    Button { store.toggleFav("series", String(s.id)) } label: {
                        Label("Moja lista", systemImage: store.isFav("series", String(s.id)) ? "checkmark" : "plus")
                    }.buttonStyle(PillStyle())
                }
                .focusSection()
                VStack(alignment: .leading, spacing: 20) {
                    RubyLabel("Serial")
                    Text(s.name).font(.system(size: 52, weight: .heavy)).lineLimit(2)
                    RatingsRow(ext: ext, provider: s.rating)
                    if let p = ext.plot ?? s.plot { Text(p).font(.system(size: 24)).foregroundStyle(W.textSecondary).lineLimit(3) }
                    if loading { ProgressView() }
                    let seasons = Array(Set(eps.map { $0.season })).sorted()
                    if seasons.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(seasons, id: \.self) { n in
                                    Button("Sezon \(n)") { season = n }.buttonStyle(PillStyle(primary: n == season))
                                }
                            }.padding(.vertical, 20).padding(.horizontal, 10)
                        }
                        .scrollClipDisabled()
                        .focusSection()
                    }
                    if !loading && eps.isEmpty { EmptyState(icon: "rectangle.stack", text: "Brak odcinków") }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(eps.filter { $0.season == season || seasons.count <= 1 }) { e in
                                Button { play(e) } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 18) {
                                            EpisodeThumb(e: e, series: s.name).frame(width: 192, height: 108)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("\(e.num). \(e.title)").font(.system(size: 26, weight: .semibold)).lineLimit(1)
                                                if let p = e.plot { Text(p).font(.system(size: 20)).foregroundStyle(.secondary).lineLimit(2) }
                                            }
                                            Spacer()
                                        }
                                        if store.progress("e\(e.id)") > 0 { ThinProgress(value: store.progress("e\(e.id)")) }
                                    }
                                }
                                .buttonStyle(CardStyle(radius: 16, padH: 20, padV: 14))
                            }
                        }
                        .padding(16)
                    }
                    .focusSection()
                }
            }
            .padding(W.marginH)
        }
        .task {
            guard let p = store.profile else { return }
            eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
            season = eps.first?.season ?? 1
            loading = false
        }
        .task { ext = await MetaService.shared.get(name: s.name, series: true, omdbKey: store.settings.omdbKey) }
    }

    private func play(_ e: Episode) {
        guard let p = store.profile else { return }
        dismiss()
        PlayerModel.shared.playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)", name: s.name, season: e.season, episode: e.num, image: s.icon,
                                   series: s, episodes: eps)
    }
}

/// Kadr odcinka 16:9; bez kadru – numer odcinka.
struct EpisodeThumb: View {
    let e: Episode
    let series: String
    var body: some View {
        ZStack {
            Color(hex: "#2C3646")
            Text("O\(e.num)").font(.system(size: 24, weight: .heavy)).foregroundStyle(Color(hex: "#DDE3EC"))
            ArtImage(url: e.image, name: series, kind: "s", season: e.season, episode: e.num, maxPixel: 400)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            VStack(alignment: .leading, spacing: 30) {
                if chans.isEmpty && movies.isEmpty && series.isEmpty {
                    EmptyState(icon: "heart", text: "Nic tu jeszcze nie ma.\nPrzytrzymaj OK na kanale, filmie lub serialu i wybierz „Dodaj do ulubionych”.").padding(.top, 120)
                }
                if !chans.isEmpty {
                    Shelf(title: "Kanały") {
                        ForEach(chans) { ch in
                            Button { nav.section = .live; PlayerModel.shared.playLive(ch, in: chans) } label: { WideCard(title: ch.name, image: ch.icon, logoStyle: true) }
                                .buttonStyle(LiftStyle())
                                .contextMenu { Button("Usuń z ulubionych") { store.toggleFav("live", String(ch.id)) } }
                        }
                    }
                }
                if !movies.isEmpty {
                    Shelf(title: "Filmy") {
                        ForEach(movies) { m in Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m", progress: store.progress("m\(m.id)")) }.buttonStyle(LiftStyle()) }
                    }
                }
                if !series.isEmpty {
                    Shelf(title: "Seriale") {
                        ForEach(series) { s in Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s") }.buttonStyle(LiftStyle()) }
                    }
                }
            }
            .padding(.bottom, W.marginV)
        }
        .sheet(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .sheet(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
    }
}

// MARK: - Szukaj (kanały, filmy i seriale naraz)

struct SearchView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var nav = Nav.shared
    @State private var q = ""
    @State private var chans: [Channel] = []
    @State private var movies: [Movie] = []
    @State private var series: [Series] = []
    @State private var busy = false
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                TextField("Szukaj kanałów, filmów i seriali…", text: $q).padding(.horizontal, W.marginH)
                if busy { ProgressView().frame(maxWidth: .infinity) }
                if q.count >= 2 && !busy && chans.isEmpty && movies.isEmpty && series.isEmpty { EmptyState(icon: "magnifyingglass", text: "Brak wyników dla „\(q)”") }
                if q.count < 2 { EmptyState(icon: "magnifyingglass", text: "Wpisz co najmniej 2 litery") }
                if !chans.isEmpty {
                    Shelf(title: "Kanały") {
                        ForEach(chans) { ch in
                            Button { nav.section = .live; PlayerModel.shared.playLive(ch, in: chans) } label: { WideCard(title: ch.name, image: ch.icon, logoStyle: true) }.buttonStyle(LiftStyle())
                        }
                    }
                }
                if !movies.isEmpty { Shelf(title: "Filmy") { ForEach(movies) { m in Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m") }.buttonStyle(LiftStyle()) } } }
                if !series.isEmpty { Shelf(title: "Seriale") { ForEach(series) { s in Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s") }.buttonStyle(LiftStyle()) } } }
            }
            .padding(.bottom, W.marginV)
        }
        .sheet(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .sheet(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task(id: q) {
            let qq = fold(q.trimmingCharacters(in: .whitespaces))
            guard qq.count >= 2 else { chans = []; movies = []; series = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)   // czekamy, aż użytkownik skończy pisać
            if Task.isCancelled { return }
            busy = true
            let (c, m, s) = (lib.channels, lib.movies, lib.series)
            let r = await Task.detached(priority: .userInitiated) {
                (Array(c.lazy.filter { fold($0.name).contains(qq) }.prefix(40)),
                 Array(m.lazy.filter { fold($0.name).contains(qq) }.prefix(40)),
                 Array(s.lazy.filter { fold($0.name).contains(qq) }.prefix(40)))
            }.value
            if Task.isCancelled { return }
            chans = r.0; movies = r.1; series = r.2; busy = false
        }
    }
}
