import SwiftUI

// MARK: - Start (wariant C: trzy panele – na żywo, kontynuuj + sport, nowości)

struct HomeView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var nav = Nav.shared
    @ObservedObject var events = EventsModel.shared
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?

    private var favChannels: [Channel] { (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } } }
    private var recentChannels: [Channel] { (store.recentCh[store.currentId ?? "-"] ?? []).compactMap { lib.chById[$0] } }
    /// rozpoczęte filmy i odcinki (bez obejrzanych do końca)
    private var continueItems: [Store.RecentVod] {
        Array(store.recentVod.filter { let p = store.progress($0.key); return p > 0.01 && p < 0.95 }.prefix(5))
    }
    /// trwające wydarzenia, potem najbliższe dzisiejsze
    private var sportNow: [LiveEvent] {
        let now = Date()
        let live = events.events.filter { $0.start <= now && $0.end > now && !$0.channels.isEmpty }
        let next = events.events.filter { $0.start > now && Calendar.current.isDateInToday($0.start) && !$0.channels.isEmpty }.sorted { $0.start < $1.start }
        return Array((live + next).prefix(3))
    }
    /// nowości: na zmianę film i serial
    private var newest: [MediaItem] {
        var out: [MediaItem] = []
        let m = lib.newMovies.prefix(6).map(MediaItem.init), s = lib.newSeries.prefix(6).map(MediaItem.init)
        for i in 0..<max(m.count, s.count) {
            if i < m.count { out.append(m[i]) }
            if i < s.count { out.append(s[i]) }
        }
        return Array(out.prefix(9))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            livePanel.frame(width: 560)
            middlePanel.frame(width: 560)
            newPanel.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, W.marginH - 20).padding(.bottom, 40)
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        // nowości: filmy i seriale dopiero po chwili i tylko, gdy nic nie gra (mniej pamięci przy Live TV)
        .task { try? await Task.sleep(nanoseconds: 8_000_000_000); if PlayerModel.shared.kind == .none { await lib.ensureVOD() } }
        .task(id: lib.channels.count) { await events.refresh() }
    }

    // MARK: panele
    private func panel<C: View>(_ title: String, more: String? = nil, action: (() -> Void)? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.system(size: 19, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby)
                Spacer()
                if let m = more, let a = action {
                    Button(m) { a() }.buttonStyle(PillStyle()).font(.system(size: 18)).fixedSize()
                }
            }
            content()
            Spacer(minLength: 0)
        }
        .padding(22)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(DK.panel))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(DK.line, lineWidth: 1))
        .focusSection()
    }

    private var livePanel: some View {
        let favs = favChannels
        let list = favs.isEmpty ? recentChannels : favs
        return panel(favs.isEmpty ? "NA ŻYWO · OSTATNIO OGLĄDANE" : "NA ŻYWO · ULUBIONE", more: "Wszystkie", action: { nav.liveCat = nil; nav.section = .live }) {
            if list.isEmpty {
                Text("Dodaj kanały do ulubionych: przytrzymaj OK na kanale w Live TV.").font(.system(size: 22)).foregroundStyle(DK.soft).padding(.top, 10)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(list) { ch in
                        Button { PlayerModel.shared.playLive(ch, in: list) } label: {
                            HStack(spacing: 16) {
                                Logo(url: ch.icon, name: ch.name).frame(width: 104, height: 60)
                                OsdRow(ch: ch)
                            }
                        }
                        .buttonStyle(CardStyle(radius: 14, padH: 14, padV: 10, scale: 1.0))
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
            }
            .clipShape(Rectangle())   // lista przewija się wewnątrz ramki panelu
        }
    }

    private var middlePanel: some View {
        panel("KONTYNUUJ OGLĄDANIE") {
            let items = continueItems
            if items.isEmpty {
                Text("Tu pojawią się rozpoczęte filmy i odcinki.").font(.system(size: 22)).foregroundStyle(DK.soft).padding(.vertical, 8)
            }
            ForEach(items, id: \.key) { r in
                Button { resume(r) } label: {
                    HStack(spacing: 16) {
                        ZStack(alignment: .bottomLeading) {
                            Color(hex: "#2C3646")
                            Text(cleanTitle(r.name).title).font(.system(size: 14, weight: .heavy)).foregroundStyle(Color(hex: "#DDE3EC")).padding(8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            ArtImage(url: r.image, name: r.name, kind: r.season != nil ? "s" : "m", maxPixel: 400)
                            Rectangle().fill(W.accentRuby).frame(width: 160 * CGFloat(store.progress(r.key)), height: 5)
                        }
                        .frame(width: 160, height: 90).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(cleanTitle(r.name).title).font(.system(size: 24, weight: .bold)).lineLimit(1)
                            Text(subtitle(r)).font(.system(size: 18)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .buttonStyle(CardStyle(radius: 14, padH: 14, padV: 10, scale: 1.0))
            }
            let sport = sportNow
            if !sport.isEmpty {
                HStack {
                    Text("SPORT DZIŚ").font(.system(size: 19, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby)
                    Spacer()
                    Button("Wydarzenia") { nav.section = .events }.buttonStyle(PillStyle()).font(.system(size: 18)).fixedSize()
                }
                .padding(.top, 12)
                ForEach(sport) { e in
                    Button { events.play(e) } label: {
                        HStack(spacing: 14) {
                            if e.start <= Date() {
                                Text("NA ŻYWO").font(.system(size: 16, weight: .heavy)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3).background(RoundedRectangle(cornerRadius: 6).fill(W.live))
                            } else {
                                Text(hm(e.start)).font(.system(size: 20, weight: .heavy)).monospacedDigit().foregroundStyle(W.accentRuby)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.title).font(.system(size: 22, weight: .bold)).lineLimit(1)
                                Text((e.channels.first.map { $0.name } ?? "") + (e.channels.count > 1 ? " · źródeł: \(e.channels.count)" : ""))
                                    .font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(CardStyle(radius: 14, padH: 14, padV: 10, scale: 1.0))
                }
            }
        }
    }

    private var newPanel: some View {
        panel("NOWOŚCI · FILMY I SERIALE", more: "Filmy", action: { nav.section = .vod }) {
            if !lib.vodLoaded {
                HStack(spacing: 14) { ProgressView(); Text("Wczytuję nowości…").foregroundStyle(DK.soft) }.padding(.top, 20)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(156), spacing: 20), count: 3), spacing: 24) {
                        ForEach(newest) { it in
                            Button {
                                if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
                            } label: {
                                Poster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind, fav: store.isFav(it.favKey, String(it.id)), width: 156)
                            }
                            .buttonStyle(LiftStyle())
                        }
                    }
                    .padding(.vertical, 18).frame(maxWidth: .infinity)   // zapas na powiększenie zaznaczonej okładki
                }
                .clipShape(Rectangle())
            }
        }
    }

    // MARK: pomocnicze
    private func subtitle(_ r: Store.RecentVod) -> String {
        if let s = r.season, let e = r.episode {
            var t = "S\(s) · O\(e)"
            let ep = episodeName(r.title)
            if !ep.isEmpty { t += " · " + ep }
            return t
        }
        let pos = store.resume[r.key] ?? 0, len = store.lengths[r.key] ?? 0
        return "Film · " + clock(pos) + (len > 0 ? " z " + clock(len) : "")
    }
    private func resume(_ r: Store.RecentVod) {
        guard let u = URL(string: r.url) else { return }
        PlayerModel.shared.playVOD(url: u, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image)
    }
}
