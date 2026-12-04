import SwiftUI

/// Film albo serial w jednej postaci (wspólny ekran zakładek Filmy i Seriale).
struct MediaItem: Identifiable, Hashable {
    let id: Int
    let name: String
    let icon: String?
    let rating: String?
    let catId: String
    let added: Double
    let series: Bool
    var kind: String { series ? "s" : "m" }
    var favKey: String { series ? "series" : "vod" }
    init(_ m: Movie) { id = m.id; name = m.name; icon = m.icon; rating = m.rating; catId = m.catId; added = m.added; series = false }
    init(_ s: Series) { id = s.id; name = s.name; icon = s.icon; rating = s.rating; catId = s.catId; added = s.modified; series = true }
}

/// Wspólne kolory ekranów w stylu odtwarzacza.
enum DK {
    static let panel = Color(hex: "#131318")
    static let deep = Color(hex: "#0C0C10")
    static let line = Color(hex: "#2E2E36")
    static let soft = Color(hex: "#B4B4BA")
    static let dim = Color(hex: "#9A9AA1")
    static let row = Color(hex: "#17171D")
}

/// Tytuł odcinka bez dopisków dostawcy: „4K-A+ - Dope Thief (2025) (US) - S01E01 - Jolly Ranchers” → „Jolly Ranchers”.
func episodeName(_ raw: String) -> String {
    var t = raw
    if let r = raw.range(of: #"[Ss]\d{1,2}\s?[EeOo]\d{1,3}"#, options: [.regularExpression, .backwards]) { t = String(raw[r.upperBound...]) }
    t = t.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|.").union(.whitespaces))
    if t.isEmpty { return "" }
    let c = cleanTitle(t).title
    return c.isEmpty ? t : c
}

/// „Lektor PL”, „Napisy PL”, „4K” – z nazwy od dostawcy (tylko gdy dostawca to w niej oznacza).
func nameTags(_ raw: String) -> [String] {
    let n = fold(raw)
    var t: [String] = []
    if n.contains("lektor") { t.append("Lektor PL") }
    if n.contains("dubbing") { t.append("Dubbing PL") }
    if n.contains("napisy") { t.append("Napisy PL") }
    if raw.range(of: #"\b(4K|UHD)\b"#, options: .regularExpression) != nil { t.append("4K") }
    return t
}

func playMovie(_ m: Movie, fromStart: Bool = false) {
    guard let p = Store.shared.profile else { return }
    if fromStart { Store.shared.resume["m\(m.id)"] = 0 }
    PlayerModel.shared.playVOD(url: Xtream(p: p).movieURL(m), title: m.name, key: "m\(m.id)", image: m.icon)
}
func playEpisode(_ e: Episode, of s: Series, eps: [Episode]) {
    guard let p = Store.shared.profile else { return }
    PlayerModel.shared.playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)", name: s.name,
                               season: e.season, episode: e.num, image: s.icon, series: s, episodes: eps)
}
/// ostatnio oglądany odcinek serialu
func lastEpisode(_ s: Series) -> Store.RecentVod? { Store.shared.recentVod.first { $0.name == s.name && $0.season != nil } }

// MARK: - Zakładki Filmy / Seriale (wariant A: kategorie | siatka | zaznaczony tytuł)

struct MediaBrowser: View {
    let sec: String   // "vod" albo "series"
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var editMode = false
    @State private var shown: [MediaItem] = []
    @State private var sort = 0
    @State private var focusedItem: MediaItem?
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @FocusState private var focusId: Int?
    private static let sorts = ["domyślnie", "najnowsze", "A–Z", "ocena"]
    private var movies: Bool { sec == "vod" }

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 6) {
                Text("KATEGORIE").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(DK.dim).padding(.horizontal, 30).padding(.top, 20)
                CategoryColumn(sec: sec, cats: movies ? lib.vodCats : lib.seriesCats, counts: movies ? lib.vodCounts : lib.seriesCounts,
                               total: movies ? lib.movies.count : lib.series.count, selected: $cat, editMode: editMode)
            }
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(DK.panel))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(DK.line, lineWidth: 1))

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("KATEGORIA · \(movies ? "FILMÓW" : "SERIALI"): \(shown.count)").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(W.accentRuby)
                    Text(cleanTitle(catTitle).title).font(.system(size: 34, weight: .heavy)).lineLimit(1)
                }
                .padding(.horizontal, 10)
                // jeden pasek narzędzi: szukanie, sortowanie i edycja list w jednej linii, ta sama wysokość
                HStack(spacing: 14) {
                    TextField(movies ? "Szukaj filmu…" : "Szukaj serialu…", text: $q).font(.system(size: 23))
                    Button { sort = (sort + 1) % Self.sorts.count } label: { Label(Self.sorts[sort], systemImage: "arrow.up.arrow.down") }
                        .buttonStyle(PillStyle()).fixedSize()
                    Button { editMode.toggle() } label: { Label(editMode ? "Gotowe" : "Edytuj", systemImage: editMode ? "checkmark" : "slider.horizontal.3") }
                        .buttonStyle(PillStyle(primary: editMode)).fixedSize()
                }
                .focusSection()
                if editMode {
                    Text("Edycja: przytrzymaj OK na kategorii – nazwa, kolejność, ukrycie").font(.system(size: 20)).foregroundStyle(DK.soft).padding(.horizontal, 10)
                }
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(196), spacing: 28), count: 4), spacing: 36) {
                        ForEach(shown) { it in
                            Button { open(it) } label: {
                                Poster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind, fav: store.isFav(it.favKey, String(it.id)),
                                       progress: it.series ? 0 : store.progress("m\(it.id)"), width: 196)
                            }
                            .buttonStyle(LiftStyle())
                            .focused($focusId, equals: it.id)
                            .onPlayPauseCommand { playNow(it) }
                            .contextMenu {
                                Button(store.isFav(it.favKey, String(it.id)) ? "Usuń z mojej listy" : "Dodaj do mojej listy") { store.toggleFav(it.favKey, String(it.id)) }
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 22)
                    if shown.isEmpty {
                        if lib.loading || lib.vodLoading || !lib.vodLoaded { VStack(spacing: 14) { ProgressView(); Text("Wczytuję \(movies ? "filmy" : "seriale")…").foregroundStyle(DK.soft) }.padding(40) }
                        else { EmptyState(icon: movies ? "film" : "rectangle.stack", text: movies ? "Brak filmów" : "Brak seriali") }
                    }
                }
                .clipShape(Rectangle())   // okładki nie wchodzą pod pasek narzędzi
                .focusSection()
            }
            .frame(width: 900)

            MediaInfoPanel(item: focusedItem)
        }
        .padding(.horizontal, W.marginH - 20).padding(.bottom, 16)
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task { await lib.ensureVOD() }
        .task(id: "\(cat)|\(q)|\(sort)|\(movies ? lib.movies.count : lib.series.count)|\(store.editsVersion)") {
            // szukanie: lista przelicza się dopiero, gdy przestaniesz pisać (186 tys. tytułów)
            if !q.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000); if Task.isCancelled { return } }
            await rebuild()
        }
        .onChange(of: focusId) { id in if let id = id, let it = shown.first(where: { $0.id == id }) { focusedItem = it } }
    }

    private var catTitle: String {
        switch cat {
        case "*all": return movies ? "Wszystkie filmy" : "Wszystkie seriale"
        case "*fav": return "Ulubione"
        default:
            let cs = movies ? lib.vodCats : lib.seriesCats
            return cs.first { $0.id == cat }.map { store.name(store.editKey(sec, "cats"), $0.id, $0.name) } ?? ""
        }
    }

    private func open(_ it: MediaItem) {
        if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
    }

    /// Play na okładce: film od miejsca, w którym skończyłeś; serial – ostatnio oglądany odcinek (albo szczegóły).
    private func playNow(_ it: MediaItem) {
        if !it.series, let m = lib.movieById[it.id] { playMovie(m); return }
        guard let s = lib.series.first(where: { $0.id == it.id }) else { return }
        if let r = lastEpisode(s), let u = URL(string: r.url) {
            PlayerModel.shared.playVOD(url: u, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image ?? s.icon, series: s)
        } else { seriesOpen = s }
    }

    private func score(_ it: MediaItem) -> Double {
        let r = RatingCache.shared.raw((it.series ? "s:" : "m:") + it.name)
        if let i = r?.imdb, let v = Double(i) { return v }
        if let f = r?.fw, f > 0 { return f }
        return Double(it.rating ?? "") ?? 0
    }

    private func rebuild() async {
        let hc = store.edit(store.editKey(sec, "cats")).hidden
        var base: [MediaItem]
        let favs = Set(store.favs[store.key(sec)] ?? [])
        if movies {
            switch cat {
            case "*all": base = lib.movies.map(MediaItem.init)
            case "*fav": base = favs.compactMap { Int($0).flatMap { lib.movieById[$0] } }.map(MediaItem.init)
            default: base = (lib.moviesByCat[cat] ?? []).map(MediaItem.init)
            }
        } else {
            switch cat {
            case "*all": base = lib.series.map(MediaItem.init)
            case "*fav": base = lib.series.filter { favs.contains(String($0.id)) }.map(MediaItem.init)
            default: base = (lib.seriesByCat[cat] ?? []).map(MediaItem.init)
            }
        }
        if sort == 3 { let sc = Dictionary(base.map { ($0.id, score($0)) }, uniquingKeysWith: { a, _ in a }); base.sort { (sc[$0.id] ?? 0) > (sc[$1.id] ?? 0) } }
        let qq = fold(q.trimmingCharacters(in: .whitespaces)), c = cat, so = sort
        let r: [MediaItem] = await Task.detached(priority: .userInitiated) {
            var l = base
            if c == "*all" && !hc.isEmpty { l = l.filter { !hc.contains($0.catId) } }
            if !qq.isEmpty { l = l.filter { fold($0.name).contains(qq) } }
            if so == 1 { l.sort { $0.added > $1.added } }
            if so == 2 { l.sort { cleanTitle($0.name).title.localizedCompare(cleanTitle($1.name).title) == .orderedAscending } }
            return l
        }.value
        if !Task.isCancelled {
            let cut = Array(r.prefix(1200))
            if cut != shown { shown = cut }
            if focusedItem == nil || !shown.contains(where: { $0.id == focusedItem?.id }) { focusedItem = shown.first }
        }
    }
}

/// Prawa kolumna: zaznaczony film / serial.
struct MediaInfoPanel: View {
    let item: MediaItem?
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @State private var info = VodInfo()
    @State private var ext = ExtMeta()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let it = item {
                ZStack {
                    Color(hex: "#1B1C22")
                    ArtImage(url: info.backdrop ?? it.icon, name: it.name, kind: it.kind, maxPixel: 900)
                }
                .frame(height: 262).frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(DK.line, lineWidth: 1))
                Text(label(it)).font(.system(size: 19, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby).lineLimit(1)
                Text(cleanTitle(it.name).title).font(.system(size: 36, weight: .heavy)).lineLimit(2)
                let chips = ext.chips(provider: it.rating)
                if !chips.isEmpty { HStack(spacing: 10) { ForEach(chips, id: \.0) { c in RatingChip(source: c.0, value: c.1) } } }
                if let p = ext.plot ?? (info.plot.isEmpty ? nil : info.plot) {
                    // dłuższy opis; gdy brakuje miejsca w panelu, skraca się pierwszy (przyciski zostają widoczne)
                    Text(p).font(.system(size: 22)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(9).layoutPriority(-1)
                }
                progressLine(it)
                HStack(spacing: 12) {
                    Button { play(it) } label: { Label(playLabel(it), systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                    Button { store.toggleFav(it.favKey, String(it.id)) } label: {
                        Label("Moja lista", systemImage: store.isFav(it.favKey, String(it.id)) ? "checkmark" : "plus")
                    }.buttonStyle(PillStyle())
                }
            } else {
                Text("Wybierz tytuł z listy").font(.system(size: 24)).foregroundStyle(DK.soft).padding(.top, 40)
            }
            Spacer(minLength: 0)
            // legenda pilota – na własnym tle, nie na okładkach
            VStack(alignment: .leading, spacing: 10) {
                legend("OK", "szczegóły filmu / serialu")
                legend("Play / Pauza", "odtwórz od razu")
                legend("przytrzymaj OK", "dodaj do mojej listy")
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DK.panel))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DK.line, lineWidth: 1))
        }
        .focusSection()
        .task(id: item?.id) {
            info = VodInfo(); ext = ExtMeta()
            guard let it = item else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)   // przy szybkim przewijaniu nie pytamy o każdy tytuł
            if Task.isCancelled { return }
            if !it.series, let p = store.profile { let v = await Xtream(p: p).vodInfo(it.id); if !Task.isCancelled { info = v } }
            let e = await MetaService.shared.get(name: it.name, series: it.series, omdbKey: store.settings.omdbKey)
            if !Task.isCancelled { ext = e }
        }
    }

    private func legend(_ k: String, _ t: String) -> some View {
        HStack(spacing: 14) {
            Text(k).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color(hex: "#15130E"))
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(W.accentRuby))
            Text(t).font(.system(size: 22, weight: .medium)).foregroundStyle(Color(hex: "#E4E4E8"))
        }
    }
    private func label(_ it: MediaItem) -> String {
        var p = [it.series ? "SERIAL" : "FILM"]
        let y = info.year.isEmpty ? cleanTitle(it.name).year.map(String.init) ?? "" : info.year
        if !y.isEmpty { p.append(y) }
        if !info.genre.isEmpty { p.append(info.genre.components(separatedBy: ",").first ?? info.genre) }
        if let d = prettyDuration(info.duration) { p.append(d) }
        return p.joined(separator: " · ").uppercased()
    }
    private func playLabel(_ it: MediaItem) -> String {
        if it.series {
            if let s = lib.series.first(where: { $0.id == it.id }), let r = lastEpisode(s), let se = r.season, let ep = r.episode { return "Wznów S\(se) · O\(ep)" }
            return "Odcinki"
        }
        return (store.resume["m\(it.id)"] ?? 0) > 60 ? "Wznów" : "Odtwórz"
    }
    @ViewBuilder private func progressLine(_ it: MediaItem) -> some View {
        if !it.series, (store.resume["m\(it.id)"] ?? 0) > 60 {
            let r = store.resume["m\(it.id)"] ?? 0, len = store.lengths["m\(it.id)"] ?? 0
            HStack(spacing: 14) {
                Text("Obejrzane \(clock(r))").monospacedDigit()
                ThinProgress(value: len > 0 ? r / len : 0).frame(height: 6)
                if len > 0 { Text(clock(len)).monospacedDigit() }
            }
            .font(.system(size: 20)).foregroundStyle(DK.soft)
        }
    }
    private func play(_ it: MediaItem) {
        if !it.series, let m = lib.movieById[it.id] { playMovie(m); return }
        guard let s = lib.series.first(where: { $0.id == it.id }) else { return }
        if let r = lastEpisode(s), let u = URL(string: r.url) {
            PlayerModel.shared.playVOD(url: u, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image ?? s.icon, series: s)
        }
    }
}

/// „02:12:00” → „2 h 12 min”, „95 min” zostaje
func prettyDuration(_ raw: String) -> String? {
    let r = raw.trimmingCharacters(in: .whitespaces)
    if r.isEmpty { return nil }
    let p = r.split(separator: ":").compactMap { Int($0) }
    guard p.count >= 2 else { return r }
    let mins = p.count == 3 ? p[0] * 60 + p[1] : p[0]
    if mins <= 0 { return nil }
    return mins >= 60 ? "\(mins / 60) h \(mins % 60) min" : "\(mins) min"
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

// MARK: - Szczegóły filmu (pełny ekran)

struct MovieDetail: View {
    @State private var m: Movie
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @Environment(\.dismiss) var dismiss
    @State private var info = VodInfo()
    @State private var ext = ExtMeta()
    init(m: Movie) { _m = State(initialValue: m) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DK.deep.ignoresSafeArea()
            ArtImage(url: info.backdrop ?? m.icon, name: m.name, kind: "m", maxPixel: 1920).frame(width: 1920, height: 1080).clipped().ignoresSafeArea()
            Color(hex: "#0C0C10").opacity(0.8).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 56) {
                    ZStack {
                        Color(hex: "#2C3646")
                        Text(cleanTitle(m.name).title.uppercased()).font(.system(size: 20, weight: .heavy)).multilineTextAlignment(.center).foregroundStyle(Color(hex: "#DDE3EC")).padding(14)
                        ArtImage(url: m.icon, name: m.name, kind: "m", maxPixel: 600)
                    }
                    .frame(width: 300, height: 450)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    VStack(alignment: .leading, spacing: 18) {
                        Text(label).font(.system(size: 20, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby).lineLimit(1)
                        Text(cleanTitle(m.name).title).font(.system(size: 66, weight: .heavy)).lineLimit(2)
                        HStack(spacing: 12) {
                            ForEach(ext.chips(provider: m.rating), id: \.0) { c in RatingChip(source: c.0, value: c.1) }
                            let tags = nameTags(m.name)
                            if !tags.isEmpty { Text(tags.joined(separator: " · ")).font(.system(size: 21)).foregroundStyle(DK.soft).padding(.leading, 8) }
                        }
                        if let p = ext.plot ?? (info.plot.isEmpty ? nil : info.plot) {
                            Text(p).font(.system(size: 24)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(9).frame(maxWidth: 1180, alignment: .leading).layoutPriority(-1)
                        }
                        credits
                        let r = store.resume["m\(m.id)"] ?? 0, len = store.lengths["m\(m.id)"] ?? 0
                        if r > 60 {
                            HStack(spacing: 14) {
                                Text("Obejrzane \(clock(r))").monospacedDigit()
                                ThinProgress(value: len > 0 ? r / len : 0).frame(height: 6)
                                if len > 0 { Text(clock(len)).monospacedDigit() }
                            }
                            .font(.system(size: 20)).foregroundStyle(DK.soft).frame(width: 640)
                        }
                        HStack(spacing: 16) {
                            if r > 60 {
                                Button { dismiss(); playMovie(m) } label: { Label("Wznów od \(clock(r))", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                                Button { dismiss(); playMovie(m, fromStart: true) } label: { Label("Od początku", systemImage: "arrow.counterclockwise") }.buttonStyle(PillStyle())
                            } else {
                                Button { dismiss(); playMovie(m) } label: { Label("Odtwórz", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                            }
                            Button { store.toggleFav("vod", String(m.id)) } label: {
                                Label("Moja lista", systemImage: store.isFav("vod", String(m.id)) ? "checkmark" : "plus")
                            }.buttonStyle(PillStyle())
                        }
                        .padding(.top, 4)
                    }
                }
                .focusSection()
                Spacer(minLength: 20)
                let more = (lib.moviesByCat[m.catId] ?? []).filter { $0.id != m.id }.prefix(24)
                if !more.isEmpty {
                    Text("Więcej z kategorii \(catName)").font(.system(size: 26, weight: .heavy)).padding(.bottom, 6)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 24) {
                            ForEach(Array(more)) { x in
                                Button { m = x } label: { Poster(title: x.name, icon: x.icon, rating: x.rating, kind: "m", width: 170) }.buttonStyle(LiftStyle())
                            }
                        }
                        .padding(.vertical, 20).padding(.horizontal, 10)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
            }
            .padding(.horizontal, 96).padding(.top, 80).padding(.bottom, 20)
        }
        .task(id: m.id) {
            info = VodInfo(); ext = ExtMeta()
            if let p = store.profile { info = await Xtream(p: p).vodInfo(m.id) }
        }
        .task(id: m.id) { ext = await MetaService.shared.get(name: m.name, series: false, omdbKey: store.settings.omdbKey) }
    }

    private var label: String {
        var p = ["FILM"]
        if !info.year.isEmpty { p.append(info.year) }
        if !info.genre.isEmpty { p.append(info.genre) }
        if let d = prettyDuration(info.duration) { p.append(d) }
        return p.joined(separator: " · ").uppercased()
    }
    private var catName: String { lib.vodCats.first { $0.id == m.catId }.map { store.name(store.editKey("vod", "cats"), $0.id, $0.name) } ?? "" }
    @ViewBuilder private var credits: some View {
        let parts: [(String, String)] = [("REŻYSERIA", info.director), ("OBSADA", info.cast)].filter { !$0.1.isEmpty }
        if !parts.isEmpty {
            HStack(spacing: 18) {
                ForEach(parts, id: \.0) { pr in
                    (Text(pr.0 + "  ").font(.system(size: 18, weight: .heavy)).foregroundColor(DK.dim) + Text(pr.1).font(.system(size: 21)).foregroundColor(DK.soft)).lineLimit(1)
                }
            }
            .frame(maxWidth: 1180, alignment: .leading)
        }
    }
}

// MARK: - Szczegóły serialu (pełny ekran)

struct SeriesDetail: View {
    let s: Series
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var eps: [Episode] = []
    @State private var season = 1
    @State private var loading = true
    @State private var ext = ExtMeta()
    @FocusState private var focus: String?

    private var seasons: [Int] { Array(Set(eps.map { $0.season })).sorted() }
    private var last: Store.RecentVod? { lastEpisode(s) }
    private var resumeEp: Episode? {
        if let r = last, let id = r.key.hasPrefix("e") ? String(r.key.dropFirst()) : nil, let e = eps.first(where: { $0.id == id }) {
            // odcinek obejrzany do końca – proponujemy następny
            if store.progress(r.key) > 0.95, let i = eps.firstIndex(of: e), i + 1 < eps.count { return eps[i + 1] }
            return e
        }
        return eps.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DK.deep.ignoresSafeArea()
            ArtImage(url: s.icon, name: s.name, kind: "s", maxPixel: 1200).frame(width: 1920, height: 1080).clipped().blur(radius: 30).ignoresSafeArea()
            Color(hex: "#0C0C10").opacity(0.82).ignoresSafeArea()
            HStack(alignment: .top, spacing: 64) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 28) {
                        ZStack {
                            Color(hex: "#2C3646")
                            Text(cleanTitle(s.name).title.uppercased()).font(.system(size: 17, weight: .heavy)).multilineTextAlignment(.center).foregroundStyle(Color(hex: "#DDE3EC")).padding(12)
                            ArtImage(url: s.icon, name: s.name, kind: "s", maxPixel: 500)
                        }
                        .frame(width: 220, height: 330)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                        VStack(alignment: .leading, spacing: 14) {
                            Text("SERIAL").font(.system(size: 19, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby)
                            Text(cleanTitle(s.name).title).font(.system(size: 46, weight: .heavy)).lineLimit(3)
                            let chips = ext.chips(provider: s.rating)
                            if !chips.isEmpty { HStack(spacing: 10) { ForEach(chips, id: \.0) { c in RatingChip(source: c.0, value: c.1) } } }
                            if !eps.isEmpty {
                                Text("\(seasons.count) \(seasons.count == 1 ? "sezon" : (seasons.count < 5 ? "sezony" : "sezonów")) · \(eps.count) odc.")
                                    .font(.system(size: 21)).foregroundStyle(DK.soft)
                            }
                        }
                    }
                    if let p = ext.plot ?? s.plot { Text(p).font(.system(size: 23)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(10).layoutPriority(-1) }
                    HStack(spacing: 14) {
                        if let e = resumeEp {
                            let isLast = last?.key == "e\(e.id)"
                            Button { dismiss(); playEpisode(e, of: s, eps: eps) } label: {
                                Label("\(isLast ? "Wznów" : (last == nil ? "Odtwórz" : "Dalej")) S\(e.season) · O\(e.num)", systemImage: "play.fill")
                            }.buttonStyle(PillStyle(primary: true))
                        }
                        Button { store.toggleFav("series", String(s.id)) } label: {
                            Label("Moja lista", systemImage: store.isFav("series", String(s.id)) ? "checkmark" : "plus")
                        }.buttonStyle(PillStyle())
                    }
                    .padding(.top, 6)
                    Spacer(minLength: 0)
                }
                .frame(width: 700)
                .focusSection()

                VStack(alignment: .leading, spacing: 14) {
                    if seasons.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(seasons, id: \.self) { n in
                                    Button("Sezon \(n)") { season = n }.buttonStyle(PillStyle(primary: n == season))
                                }
                            }
                            .padding(.vertical, 14).padding(.horizontal, 8)
                        }
                        .scrollClipDisabled()
                        .focusSection()
                    } else {
                        Text(seasons.first.map { "SEZON \($0)" } ?? "ODCINKI").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(DK.dim).padding(.horizontal, 8).padding(.top, 8)
                    }
                    if loading { ProgressView().padding(30) }
                    if !loading && eps.isEmpty { EmptyState(icon: "rectangle.stack", text: "Brak odcinków") }
                    ScrollViewReader { sv in
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(eps.filter { $0.season == season || seasons.count <= 1 }) { e in
                                    let key = "e\(e.id)"
                                    let prog = store.progress(key)
                                    let isLast = last?.key == key
                                    Button { dismiss(); playEpisode(e, of: s, eps: eps) } label: {
                                        HStack(spacing: 20) {
                                            EpisodeThumb(e: e, series: s.name).frame(width: 160, height: 90)
                                            VStack(alignment: .leading, spacing: 7) {
                                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                                    Text("\(e.num). \(episodeName(e.title).isEmpty ? "Odcinek \(e.num)" : episodeName(e.title))").font(.system(size: 26, weight: .bold)).lineLimit(1)
                                                    let r = store.resume[key] ?? 0
                                                    Text(prog > 0.95 ? "obejrzany" : (r > 60 ? "wznów od \(clock(r))" : "")).font(.system(size: 19)).foregroundStyle(.secondary)
                                                }
                                                if let p = e.plot, !p.isEmpty { Text(p).font(.system(size: 19)).foregroundStyle(.secondary).lineLimit(1) }
                                                ThinProgress(value: prog).frame(height: 5).opacity(prog > 0 ? 1 : 0)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            if let sec = e.secs { Text("\(max(1, sec / 60)) min").font(.system(size: 21)).foregroundStyle(.secondary) }
                                        }
                                    }
                                    .buttonStyle(CardStyle(selected: isLast, radius: 16, padH: 18, padV: 10, scale: 1.0))
                                    .focused($focus, equals: e.id)
                                    .id(e.id)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .onChange(of: loading) { _ in if let e = resumeEp { sv.scrollTo(e.id, anchor: .center) } }
                    }
                    .focusSection()
                }
                .padding(28)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(DK.deep))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(DK.line, lineWidth: 1))
            }
            .padding(.horizontal, 96).padding(.top, 70).padding(.bottom, 50)
        }
        .task {
            guard let p = store.profile else { return }
            eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
            season = resumeEp?.season ?? eps.first?.season ?? 1
            loading = false
        }
        .task { ext = await MetaService.shared.get(name: s.name, series: true, omdbKey: store.settings.omdbKey) }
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
