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
