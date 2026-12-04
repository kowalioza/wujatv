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
    /// wyniki z aktywnych list (kategorii widocznych w aplikacji)
    @State private var chans: [Channel] = []
    @State private var movies: [Movie] = []
    @State private var series: [Series] = []
    /// wyniki z list ukrytych – pokazywane osobno, pod wynikami z aktywnych list
    @State private var xChans: [Channel] = []
    @State private var xMovies: [Movie] = []
    @State private var xSeries: [Series] = []
    @State private var busy = false
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    private var mainEmpty: Bool { chans.isEmpty && movies.isEmpty && series.isEmpty }
    private var otherEmpty: Bool { xChans.isEmpty && xMovies.isEmpty && xSeries.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                TextField("Szukaj kanałów, filmów i seriali…", text: $q).padding(.horizontal, W.marginH)
                if busy { ProgressView().frame(maxWidth: .infinity) }
                if q.count >= 2 && !busy && mainEmpty && otherEmpty { EmptyState(icon: "magnifyingglass", text: "Brak wyników dla „\(q)”") }
                if q.count < 2 { EmptyState(icon: "magnifyingglass", text: "Wpisz co najmniej 2 litery") }
                if q.count >= 2 && !busy && mainEmpty && !otherEmpty {
                    Text("Brak wyników na Twoich aktywnych listach").font(.system(size: 24)).foregroundStyle(.secondary).padding(.horizontal, W.marginH)
                }
                channelShelf("Kanały", chans)
                movieShelf("Filmy", movies)
                seriesShelf("Seriale", series)
                if !otherEmpty {
                    // wyraźne oddzielenie: wyniki z list, które są ukryte
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1)
                        HStack(spacing: 14) {
                            Image(systemName: "eye.slash").font(.system(size: 28, weight: .semibold))
                            Text("SPOZA TWOICH LIST").font(.system(size: 26, weight: .heavy)).tracking(2)
                        }
                        .foregroundStyle(W.accentRuby)
                        Text("Te wyniki pochodzą z kategorii, które masz ukryte.").font(.system(size: 22)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, W.marginH).padding(.top, 10)
                    Group {
                        channelShelf("Kanały spoza Twoich list", xChans)
                        movieShelf("Filmy spoza Twoich list", xMovies)
                        seriesShelf("Seriale spoza Twoich list", xSeries)
                    }
                    .opacity(0.8)
                }
            }
            .padding(.bottom, W.marginV)
        }
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .task { await lib.ensureVOD() }
        .task(id: q) {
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

    @ViewBuilder private func channelShelf(_ title: String, _ list: [Channel]) -> some View {
        if !list.isEmpty {
            Shelf(title: title) {
                ForEach(list) { ch in
                    Button { nav.section = .live; PlayerModel.shared.playLive(ch, in: list) } label: { WideCard(title: ch.name, image: ch.icon, logoStyle: true) }.buttonStyle(LiftStyle())
                }
            }
        }
    }
    @ViewBuilder private func movieShelf(_ title: String, _ list: [Movie]) -> some View {
        if !list.isEmpty { Shelf(title: title) { ForEach(list) { m in Button { movieOpen = m } label: { Poster(title: m.name, icon: m.icon, rating: m.rating, kind: "m") }.buttonStyle(LiftStyle()) } } }
    }
    @ViewBuilder private func seriesShelf(_ title: String, _ list: [Series]) -> some View {
        if !list.isEmpty { Shelf(title: title) { ForEach(list) { s in Button { seriesOpen = s } label: { Poster(title: s.name, icon: s.icon, rating: s.rating, kind: "s") }.buttonStyle(LiftStyle()) } } }
    }
}
