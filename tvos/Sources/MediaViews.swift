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
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        // filmy i seriale na półki ekranu Start – dopiero po chwili i tylko, gdy nic nie gra (mniej pamięci przy Live TV)
        .task { try? await Task.sleep(nanoseconds: 20_000_000_000); if PlayerModel.shared.kind == .none { await lib.ensureVOD() } }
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

struct VodView: View { var body: some View { MediaBrowser(sec: "vod") } }
struct SeriesView: View { var body: some View { MediaBrowser(sec: "series") } }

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
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task { await lib.ensureVOD() }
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
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task { await lib.ensureVOD() }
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
