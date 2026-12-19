import SwiftUI

/// Filmy / Seriale: kategorie po lewej, siatka okładek po prawej; klik otwiera szczegóły.
struct MacMedia: View {
    let sec: String
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var sort = 0
    @State private var shown: [MediaItem] = []
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @Environment(\.macCompact) private var compact
    private static let sorts = ["domyślnie", "najnowsze", "A–Z", "ocena"]
    private var movies: Bool { sec == "vod" }
    private var cats: [Category] { store.apply(store.editKey(sec, "cats"), movies ? lib.vodCats : lib.seriesCats, id: { $0.id }, showHidden: false) }
    private var counts: [String: Int] { movies ? lib.vodCounts : lib.seriesCounts }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {   // leniwie: setki kategorii VOD nie są budowane naraz
                    MLabel("Kategorie").padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
                    catRow(movies ? "Wszystkie filmy" : "Wszystkie seriale", "*all", movies ? lib.movies.count : lib.series.count, icon: "square.grid.2x2")
                    catRow("Moja lista", "*fav", (store.favs[store.key(sec)] ?? []).count, icon: "bookmark")
                    Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 8)
                    ForEach(cats) { c in catRow(cleanCat(store.name(store.editKey(sec, "cats"), c.id, c.name)), c.id, counts[c.id] ?? 0, icon: nil) }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .frame(width: compact ? 200 : 236)
            Rectangle().fill(Color.white.opacity(0.05)).frame(width: 1)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(catName).font(MFont.section).lineLimit(1)
                    Text("\(shown.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(M.text3).monospacedDigit()
                    Spacer(minLength: 12)
                    TextField("Szukaj w tej kategorii", text: $q).modifier(MField(width: compact ? 200 : 260))
                    Button { sort = (sort + 1) % Self.sorts.count } label: { Label(Self.sorts[sort], systemImage: "arrow.up.arrow.down") }.buttonStyle(MButton())
                        .help("Kolejność: kliknij, aby zmienić")
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 20)], spacing: 24) {
                        ForEach(shown, id: \.self) { it in
                            Button { open(it) } label: {
                                MPoster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind, fav: store.isFav(it.favKey, String(it.id)),
                                        progress: it.series ? 0 : store.progress("m\(it.id)"))
                            }
                            .buttonStyle(MPlain())
                            .contextMenu {
                                Button(store.isFav(it.favKey, String(it.id)) ? "Usuń z mojej listy" : "Dodaj do mojej listy") { store.toggleFav(it.favKey, String(it.id)) }
                            }
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 4)
                    if shown.isEmpty {
                        if lib.loading || lib.vodLoading || !lib.vodLoaded {
                            VStack(spacing: 10) { ProgressView(); Text("Wczytuję \(movies ? "filmy" : "seriale")…").font(MFont.meta).foregroundStyle(M.text2) }.frame(maxWidth: .infinity).padding(40)
                        } else {
                            Text(movies ? "Brak filmów" : "Brak seriali").font(MFont.meta).foregroundStyle(M.text2).frame(maxWidth: .infinity).padding(40)
                        }
                    }
                }
            }
            .padding(.leading, compact ? 20 : 28).padding(.trailing, compact ? 24 : 36).padding(.top, 4).padding(.bottom, 12)
        }
        .modifier(MacDetailSheets(movie: $movieOpen, series: $seriesOpen))
        .task { await lib.ensureVOD() }
        .task(id: "\(cat)|\(q)|\(sort)|\(movies ? lib.movies.count : lib.series.count)|\(store.editsVersion)") {
            if !q.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000); if Task.isCancelled { return } }
            await rebuild()
        }
    }

    private var catName: String {
        switch cat {
        case "*all": return movies ? "Wszystkie filmy" : "Wszystkie seriale"
        case "*fav": return "Moja lista"
        default: return (movies ? lib.vodCats : lib.seriesCats).first { $0.id == cat }.map { cleanCat(store.name(store.editKey(sec, "cats"), $0.id, $0.name)) } ?? ""
        }
    }
    private func cleanCat(_ n: String) -> String { let c = cleanTitle(n).title; return c.isEmpty ? n : c }

    private func catRow(_ t: String, _ id: String, _ n: Int, icon: String?) -> some View {
        Button { cat = id } label: {
            HStack(spacing: 9) {
                if let i = icon { Image(systemName: i).font(.system(size: 12, weight: .medium)).frame(width: 16) }
                Text(t).font(.system(size: 13, weight: cat == id ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 6)
                Text("\(n)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(cat == id ? M.gold : M.text3)
            }
            .padding(.horizontal, 12).frame(height: 34)
        }
        .buttonStyle(MRow(selected: cat == id, radius: 9, accent: true))
        .help(t)
    }

    private func open(_ it: MediaItem) {
        if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
    }

    private func rebuild() async {
        let hc = store.edit(store.editKey(sec, "cats")).hidden
        var base: [MediaItem]
        let favs = Set(store.favs[store.key(sec)] ?? [])
        if movies {
            switch cat {
            case "*all": base = lib.movies.map { MediaItem($0) }
            case "*fav": base = favs.compactMap { Int($0).flatMap { lib.movieById[$0] } }.map { MediaItem($0) }
            default: base = (lib.moviesByCat[cat] ?? []).map { MediaItem($0) }
            }
        } else {
            switch cat {
            case "*all": base = lib.series.map { MediaItem($0) }
            case "*fav": base = lib.series.filter { favs.contains(String($0.id)) }.map { MediaItem($0) }
            default: base = (lib.seriesByCat[cat] ?? []).map { MediaItem($0) }
            }
        }
        let qq = fold(q.trimmingCharacters(in: .whitespaces)), c = cat, so = sort
        let start = base
        let r: [MediaItem] = await Task.detached(priority: .userInitiated) {
            var l = start
            if c == "*all" && !hc.isEmpty { l = l.filter { !hc.contains($0.catId) } }
            if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
            if so == 1 { l.sort { $0.added > $1.added } }
            if so == 2 { l.sort { cleanTitle($0.name).title.localizedCompare(cleanTitle($1.name).title) == .orderedAscending } }
            if so == 3 { l.sort { (Double($0.rating ?? "") ?? 0) > (Double($1.rating ?? "") ?? 0) } }
            return l
        }.value
        if !Task.isCancelled {
            let cut = Array(r.prefix(1200))
            if cut != shown { shown = cut }
        }
    }
}

// MARK: - Szczegóły filmu

struct MacMovieDetail: View {
    let m: Movie
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var info = VodInfo()
    @State private var ext = ExtMeta()

    private var label: String {
        var p = ["FILM"]
        if !info.year.isEmpty { p.append(info.year) }
        if !info.genre.isEmpty { p.append(info.genre) }
        if let d = prettyDuration(info.duration) { p.append(d) }
        return p.joined(separator: " · ").uppercased()
    }

    var body: some View {
        let r = store.resume["m\(m.id)"] ?? 0
        let len = store.lengths["m\(m.id)"] ?? 0
        ZStack(alignment: .topLeading) {
            // tło: kadr filmu od dostawcy (bez dodatkowych wyszukiwań), przyciemniony dla czytelności
            ArtImage(url: info.backdrop ?? m.icon, name: m.name, maxPixel: 1400)
                .frame(width: 940, height: 600).clipped()
                .opacity(0.55)
            LinearGradient(stops: [.init(color: M.bg.opacity(0.97), location: 0), .init(color: M.bg.opacity(0.88), location: 0.45), .init(color: M.bg.opacity(0.45), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, M.bg], startPoint: .center, endPoint: .bottom)
            HStack(alignment: .top, spacing: 32) {
                MPoster(title: m.name, icon: m.icon, caption: false).frame(width: 230)
                VStack(alignment: .leading, spacing: 14) {
                    MLabel(label)
                    Text(cleanTitle(m.name).title).font(.system(size: 36, weight: .bold)).tracking(-0.6).lineLimit(2).minimumScaleFactor(0.7)
                    MacChips(chips: ext.chips(provider: m.rating), tags: nameTags(m.name))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let p = ext.plot ?? (info.plot.isEmpty ? nil : info.plot) {
                                Text(p).font(.system(size: 14)).foregroundStyle(Color(hex: "#D6D6DC")).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if !info.director.isEmpty { credit("Reżyseria", info.director) }
                            if !info.cast.isEmpty { credit("Obsada", info.cast) }
                        }
                    }
                    if r > 60 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(len > 0 ? "Obejrzano \(clock(r)) z \(clock(len))" : "Obejrzano \(clock(r))").font(.system(size: 12)).foregroundStyle(M.text2)
                            if len > 0 { MProgress(value: r / len, height: 4).frame(maxWidth: 320) }
                        }
                    }
                    HStack(spacing: 10) {
                        Button { close(); playMovie(m) } label: { Label(r > 60 ? "Wznów od \(clock(r))" : "Odtwórz", systemImage: "play.fill") }.buttonStyle(MButton(.primary, large: true))
                        if r > 60 { Button { close(); playMovie(m, fromStart: true) } label: { Label("Od początku", systemImage: "arrow.counterclockwise") }.buttonStyle(MButton(.secondary, large: true)) }
                        Button { store.toggleFav("vod", String(m.id)) } label: {
                            Label("Moja lista", systemImage: store.isFav("vod", String(m.id)) ? "checkmark" : "plus")
                        }.buttonStyle(MButton(.secondary, large: true))
                    }
                }
            }
            .padding(32)
            Button { close() } label: { Image(systemName: "xmark") }.buttonStyle(MIconButton(size: 34, onVideo: true)).help("Zamknij (Esc)")
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .topTrailing).padding(18)
        }
        .frame(width: 940, height: 600)
        .background(M.bg)
        .task(id: m.id) { if let p = store.profile { info = await Xtream(p: p).vodInfo(m.id) } }
        .task(id: m.id) { ext = await MetaService.shared.get(name: m.name, series: false, omdbKey: store.settings.omdbKey) }
    }

    private func credit(_ k: String, _ v: String) -> some View {
        (Text(k + "  ").foregroundColor(M.text3) + Text(v).foregroundColor(Color(hex: "#D6D6DC"))).font(.system(size: 12.5)).lineLimit(2)
    }
}

/// Oceny (IMDb, Filmweb) i dopiski z nazwy (Lektor PL, 4K).
struct MacChips: View {
    let chips: [(String, String)]
    let tags: [String]
    var body: some View {
        HStack(spacing: 8) {
            ForEach(chips, id: \.0) { c in
                (Text(c.0 + "  ").foregroundColor(M.gold) + Text(c.1).foregroundColor(M.text)).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            if !tags.isEmpty {
                ForEach(tags, id: \.self) { t in
                    Text(t).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(M.text2)
                        .padding(.horizontal, 8).frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
                }
            }
        }
    }
}

// MARK: - Szczegóły serialu

struct MacSeriesDetail: View {
    let s: Series
    let close: () -> Void
    @EnvironmentObject var store: Store
    @State private var eps: [Episode] = []
    @State private var season = 1
    @State private var loading = true
    @State private var ext = ExtMeta()

    private var seasons: [Int] { Array(Set(eps.map { $0.season })).sorted() }
    private var last: Store.RecentVod? { lastEpisode(s) }
    private var resumeEp: Episode? {
        if let r = last, r.key.hasPrefix("e"), let e = eps.first(where: { $0.id == String(r.key.dropFirst()) }) {
            // odcinek obejrzany do końca – proponujemy następny
            if store.progress(r.key) > 0.95, let i = eps.firstIndex(of: e), i + 1 < eps.count { return eps[i + 1] }
            return e
        }
        return eps.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // tło: rozmyta okładka serialu (dostawca nie podaje kadru tła dla seriali)
            ArtImage(url: s.icon, name: s.name, maxPixel: 600)
                .frame(width: 960, height: 640).clipped()
                .blur(radius: 40).opacity(0.35)
            LinearGradient(colors: [M.bg.opacity(0.6), M.bg], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    MPoster(title: s.name, icon: s.icon, caption: false).frame(width: 210)
                    MacChips(chips: ext.chips(provider: s.rating), tags: [])
                    if !eps.isEmpty { Text("Sezonów: \(seasons.count) · odcinków: \(eps.count)").font(.system(size: 12)).foregroundStyle(M.text2) }
                    Button { store.toggleFav("series", String(s.id)) } label: {
                        Label("Moja lista", systemImage: store.isFav("series", String(s.id)) ? "checkmark" : "plus")
                    }.buttonStyle(MButton())
                }
                .frame(width: 210)
                VStack(alignment: .leading, spacing: 14) {
                    MLabel("Serial")
                    Text(cleanTitle(s.name).title).font(.system(size: 34, weight: .bold)).tracking(-0.6).lineLimit(2).minimumScaleFactor(0.7)
                    if let p = ext.plot ?? s.plot { Text(p).font(.system(size: 13.5)).foregroundStyle(Color(hex: "#D6D6DC")).lineSpacing(3).lineLimit(5) }
                    HStack(spacing: 10) {
                        if let e = resumeEp {
                            let isLast = last?.key == "e\(e.id)"
                            Button { close(); playEpisode(e, of: s, eps: eps) } label: {
                                Label("\(isLast ? "Wznów" : (last == nil ? "Odtwórz" : "Dalej")) S\(e.season) · O\(e.num)", systemImage: "play.fill")
                            }.buttonStyle(MButton(.primary, large: true))
                        }
                        if seasons.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(seasons, id: \.self) { n in
                                        Button { season = n } label: { Text("Sezon \(n)").font(.system(size: 12.5, weight: season == n ? .semibold : .regular)).padding(.horizontal, 12).frame(height: 32) }
                                            .buttonStyle(MRow(selected: season == n, radius: 9, accent: true))
                                    }
                                }
                            }
                        }
                    }
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(20) }
                    else if eps.isEmpty { Text("Brak odcinków u dostawcy").font(MFont.meta).foregroundStyle(M.text2) }
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(eps.filter { $0.season == season }) { e in episodeRow(e) }
                        }
                    }
                }
            }
            .padding(30)
            Button { close() } label: { Image(systemName: "xmark") }.buttonStyle(MIconButton(size: 34, onVideo: true)).help("Zamknij (Esc)")
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .topTrailing).padding(18)
        }
        .frame(width: 960, height: 640)
        .background(M.bg)
        .task {
            guard let p = store.profile else { loading = false; return }
            eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
            if let e = resumeEp { season = e.season } else if let f = seasons.first { season = f }
            loading = false
        }
        .task { ext = await MetaService.shared.get(name: s.name, series: true, omdbKey: store.settings.omdbKey) }
    }

    private func episodeRow(_ e: Episode) -> some View {
        let prog = store.progress("e\(e.id)")
        let name = episodeName(e.title)
        return Button { close(); playEpisode(e, of: s, eps: eps) } label: {
            HStack(spacing: 14) {
                Color(hex: "#1E1F26").frame(width: 128, height: 72)
                    .overlay { Text("O\(e.num)").font(.system(size: 14, weight: .semibold)).foregroundStyle(M.text3) }
                    .overlay { ArtImage(url: e.image, name: s.name, kind: "s", season: e.season, episode: e.num, maxPixel: 300) }
                    .clipped()
                    .overlay(alignment: .bottom) { if prog > 0 { MProgress(value: prog, height: 3, track: Color.black.opacity(0.5)) } }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(e.num). \(name.isEmpty ? "Odcinek \(e.num)" : name)").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let p = e.plot, !p.isEmpty { Text(p).font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(2) }
                    if let sec = e.secs, sec > 60 { Text("\(sec / 60) min").font(.system(size: 11)).foregroundStyle(M.text3) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .buttonStyle(MRow(radius: 12))
    }
}

// MARK: - Ulubione

struct MacFavs: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @Environment(\.macCompact) private var compact
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    var body: some View {
        let chans = (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } }
        let movies = (store.favs[store.key("vod")] ?? []).compactMap { Int($0).flatMap { lib.movieById[$0] } }
        let fs = Set(store.favs[store.key("series")] ?? [])
        let series = fs.isEmpty ? [] : lib.series.filter { fs.contains(String($0.id)) }
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if chans.isEmpty && movies.isEmpty && series.isEmpty {
                    MacEmpty(icon: "heart", title: "Nic tu jeszcze nie ma", text: "Kliknij prawym przyciskiem kanał, film albo serial i dodaj go do ulubionych.")
                }
                MacResults(title: "Kanały", chans: chans, movies: [], series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                MacResults(title: "Filmy", chans: [], movies: movies, series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                MacResults(title: "Seriale", chans: [], movies: [], series: series, movieOpen: $movieOpen, seriesOpen: $seriesOpen)
            }
            .padding(.horizontal, compact ? 24 : 36).padding(.top, 2).padding(.bottom, 32)
        }
        .modifier(MacDetailSheets(movie: $movieOpen, series: $seriesOpen))
        .task { await lib.ensureVOD() }
    }
}

/// Półka wyników: kanały (lista w kolumnach) albo okładki filmów / seriali.
struct MacResults: View {
    let title: String
    let chans: [Channel]
    let movies: [Movie]
    let series: [Series]
    @Binding var movieOpen: Movie?
    @Binding var seriesOpen: Series?
    @EnvironmentObject var store: Store

    var body: some View {
        if !chans.isEmpty || !movies.isEmpty || !series.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Text(title).font(MFont.section)
                    Text("\(chans.count + movies.count + series.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(M.text3).monospacedDigit()
                }
                if !chans.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 440), spacing: 12)], alignment: .leading, spacing: 4) {
                        ForEach(chans) { ch in
                            MacChannelRow(ch: ch, name: ch.name, playing: false) { MacUI.shared.section = .live; MacUI.shared.playLive(ch, in: chans, full: false) }
                                .contextMenu { Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) } }
                        }
                    }
                }
                if !movies.isEmpty || !series.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 20)], alignment: .leading, spacing: 24) {
                        ForEach(movies) { m in
                            Button { movieOpen = m } label: { MPoster(title: m.name, icon: m.icon, rating: m.rating, kind: "m", progress: store.progress("m\(m.id)")) }.buttonStyle(MPlain())
                        }
                        ForEach(series) { s in
                            Button { seriesOpen = s } label: { MPoster(title: s.name, icon: s.icon, rating: s.rating, kind: "s") }.buttonStyle(MPlain())
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Szukaj (kanały, filmy i seriale naraz; najpierw aktywne listy, potem wyraźnie oddzielone wyniki z ukrytych)

struct MacSearch: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @State private var chans: [Channel] = []
    @State private var movies: [Movie] = []
    @State private var series: [Series] = []
    @State private var xChans: [Channel] = []
    @State private var xMovies: [Movie] = []
    @State private var xSeries: [Series] = []
    @State private var busy = false
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @Environment(\.macCompact) private var compact

    private var mainEmpty: Bool { chans.isEmpty && movies.isEmpty && series.isEmpty }
    private var otherEmpty: Bool { xChans.isEmpty && xMovies.isEmpty && xSeries.isEmpty }

    var body: some View {
        let q = ui.query
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if busy { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Szukam…").font(MFont.meta).foregroundStyle(M.text2) } }
                if q.count < 2 { MacEmpty(icon: "magnifyingglass", title: "Szukaj kanałów, filmów i seriali", text: "Wpisz co najmniej 2 litery w polu „Szukaj” u góry (⌘F).") }
                if q.count >= 2 && !busy && mainEmpty && otherEmpty { MacEmpty(icon: "questionmark.circle", title: "Brak wyników dla „\(q)”", text: "Spróbuj innej nazwy albo krótszego fragmentu.") }
                if q.count >= 2 && !busy && mainEmpty && !otherEmpty { Text("Brak wyników na Twoich aktywnych listach").font(MFont.meta).foregroundStyle(M.text2) }
                MacResults(title: "Kanały", chans: chans, movies: [], series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                MacResults(title: "Filmy", chans: [], movies: movies, series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                MacResults(title: "Seriale", chans: [], movies: [], series: series, movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                if !otherEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.bottom, 8)
                        Label("Spoza Twoich list", systemImage: "eye.slash").font(.system(size: 16, weight: .semibold)).foregroundStyle(M.goldHi)
                        Text("Te wyniki pochodzą z kategorii, które masz ukryte.").font(.system(size: 12.5)).foregroundStyle(M.text2)
                    }
                    Group {
                        MacResults(title: "Kanały spoza Twoich list", chans: xChans, movies: [], series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                        MacResults(title: "Filmy spoza Twoich list", chans: [], movies: xMovies, series: [], movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                        MacResults(title: "Seriale spoza Twoich list", chans: [], movies: [], series: xSeries, movieOpen: $movieOpen, seriesOpen: $seriesOpen)
                    }
                    .opacity(0.8)
                }
            }
            .padding(.horizontal, compact ? 24 : 36).padding(.top, 2).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(MacDetailSheets(movie: $movieOpen, series: $seriesOpen))
        .task { await lib.ensureVOD() }
        .task(id: ui.query) { await search(ui.query) }
    }

    private func search(_ q: String) async {
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        guard qq.count >= 2 else { chans = []; movies = []; series = []; xChans = []; xMovies = []; xSeries = []; return }
        try? await Task.sleep(nanoseconds: 350_000_000)   // czekamy, aż użytkownik skończy pisać
        if Task.isCancelled { return }
        busy = true
        let (c, m, s) = (lib.channels, lib.movies, lib.series)
        let hLive = store.edit(store.editKey("live", "cats")).hidden, hCh = store.edit(store.editKey("live", "ch")).hidden
        let hVod = store.edit(store.editKey("vod", "cats")).hidden, hSer = store.edit(store.editKey("series", "cats")).hidden
        let r = await Task.detached(priority: .userInitiated) { () -> ([Channel], [Channel], [Movie], [Movie], [Series], [Series]) in
            func split<T>(_ all: [T], name: (T) -> String, hidden: (T) -> Bool) -> ([T], [T]) {
                var a: [T] = [], b: [T] = []
                for x in all where fold(name(x)).contains(qq) {
                    if hidden(x) { if b.count < 40 { b.append(x) } } else if a.count < 40 { a.append(x) }
                    if a.count >= 40 && b.count >= 40 { break }
                }
                return (a, b)
            }
            let cc = split(c, name: { $0.name }, hidden: { hLive.contains($0.catId) || hCh.contains(String($0.id)) })
            let mm = split(m, name: { $0.name }, hidden: { hVod.contains($0.catId) })
            let ss = split(s, name: { $0.name }, hidden: { hSer.contains($0.catId) })
            return (cc.0, cc.1, mm.0, mm.1, ss.0, ss.1)
        }.value
        if Task.isCancelled { return }
        chans = r.0; xChans = r.1; movies = r.2; xMovies = r.3; series = r.4; xSeries = r.5; busy = false
    }
}

/// Pusty stan ekranu: ikona, tytuł i podpowiedź.
struct MacEmpty: View {
    let icon: String
    let title: String
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(M.text3)
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(M.text).multilineTextAlignment(.center)
            Text(text).font(MFont.meta).foregroundStyle(M.text2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }
}
