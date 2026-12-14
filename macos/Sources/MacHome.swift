import SwiftUI

/// Okładka 2:3 z oceną i paskiem postępu (rozmiar dopasowuje się do siatki).
struct MPoster: View {
    let title: String
    let icon: String?
    var rating: String? = nil
    var kind: String? = nil
    var fav = false
    var progress: Double = 0
    @State private var chips: [(String, String)] = []
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    ZStack {
                        LinearGradient(colors: [Color(hex: "#2A2B33"), Color(hex: "#1A1B22")], startPoint: .top, endPoint: .bottom)
                        Text(cleanTitle(title).title).font(.system(size: 12, weight: .semibold)).foregroundStyle(W.textSecondary).multilineTextAlignment(.center).padding(8)
                        ArtImage(url: icon, name: title, kind: kind, maxPixel: 400)
                    }
                }
                .clipped()
                .overlay(alignment: .bottom) { if progress > 0 { ThinProgress(value: progress).padding(.horizontal, 8).padding(.bottom, 7) } }
                .overlay(alignment: .topTrailing) { if fav { Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(M.gold).padding(7) } }
                .overlay(alignment: .topLeading) { badge.padding(7) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hover ? Color.white.opacity(0.7) : W.glassSpecularBorder, lineWidth: hover ? 2 : 1))
            Text(cleanTitle(title).title).font(.system(size: 13, weight: .semibold)).lineLimit(1).foregroundStyle(hover ? W.textPrimary : Color(hex: "#D2D2D7"))
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .task(id: title) {
            guard let k = kind else { return }
            let omdb = Store.shared.settings.omdbKey
            if let c = RatingCache.shared.get((k == "s" ? "s:" : "m:") + title, wantImdb: !omdb.isEmpty) { chips = c.chips; return }
            chips = []
            try? await Task.sleep(nanoseconds: 450_000_000)   // przy szybkim przewijaniu nie pytamy o okładki, które tylko mignęły
            if Task.isCancelled { return }
            if let r = await MetaService.shared.ratings(name: title, series: k == "s", omdbKey: omdb), !Task.isCancelled { chips = r.chips }
        }
    }

    @ViewBuilder private var badge: some View {
        if let c = chips.first {
            chip(c.0, c.1)
        } else if let r = rating, let v = Double(r), v > 0 {
            chip("★", String(format: "%.1f", v))
        }
    }
    private func chip(_ a: String, _ b: String) -> some View {
        (Text(a + " ").foregroundColor(M.gold) + Text(b).foregroundColor(W.textPrimary)).font(.system(size: 11, weight: .heavy))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.82)))
    }
}

/// Otwarty film albo serial (okno szczegółów nad bieżącą zakładką).
struct MacDetailSheets: ViewModifier {
    @Binding var movie: Movie?
    @Binding var series: Series?
    @EnvironmentObject var store: Store
    func body(content: Content) -> some View {
        content
            .sheet(item: $movie) { m in MacMovieDetail(m: m) { movie = nil }.environmentObject(store) }
            .sheet(item: $series) { s in MacSeriesDetail(s: s) { series = nil }.environmentObject(store) }
    }
}

// MARK: - Start

struct MacHome: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var events = EventsModel.shared
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @State private var newest: [MediaItem] = []

    private var favChannels: [Channel] { (store.favs[store.key("live")] ?? []).compactMap { Int($0).flatMap { lib.chById[$0] } } }
    private var recentChannels: [Channel] { (store.recentCh[store.currentId ?? "-"] ?? []).compactMap { lib.chById[$0] } }
    private var continueItems: [Store.RecentVod] {
        Array(store.recentVod.filter { let p = store.progress($0.key); return p > 0.01 && p < 0.95 }.prefix(5))
    }
    private var sportNow: [LiveEvent] {
        let now = Date()
        let live = events.events.filter { $0.start <= now && $0.end > now && !$0.channels.isEmpty }
        let next = events.events.filter { $0.start > now && Calendar.current.isDateInToday($0.start) && !$0.channels.isEmpty }.sorted { $0.start < $1.start }
        return Array((live + next).prefix(5))
    }
    private var hiddenMovieCats: Set<String> { store.edit(store.editKey("vod", "cats")).hidden }
    private var hiddenSeriesCats: Set<String> { store.edit(store.editKey("series", "cats")).hidden }
    private var newestKey: String { "\(lib.vodLoaded)|\(lib.movies.count)|\(lib.series.count)|\(store.editsVersion)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Start").font(.system(size: 22, weight: .heavy))
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 30)) { c in Text(dayLine(c.date)).font(.system(size: 13)).foregroundStyle(M.dim) }
                }
                HStack(alignment: .top, spacing: 16) {
                    sportPanel
                    livePanel
                    continuePanel
                }
                newPanel
            }
            .padding(20)
        }
        .padding(.top, 28)
        .modifier(MacDetailSheets(movie: $movieOpen, series: $seriesOpen))
        .task { try? await Task.sleep(nanoseconds: 4_000_000_000); if PlayerModel.shared.kind == .none { await lib.ensureVOD() } }
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await events.refresh() }
        .task(id: newestKey) { await rebuildNewest() }
    }

    private func dayLine(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "pl_PL"); f.dateFormat = "EEEE, HH:mm"
        return f.string(from: d)
    }

    private func panel<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MLabel(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .mCard()
    }

    private var sportPanel: some View {
        let sport = sportNow
        return panel(sport.contains { $0.start <= Date() } ? "NA ŻYWO TERAZ · SPORT" : "SPORT DZIŚ") {
            if sport.isEmpty { Text(events.loading ? "Wczytuję wydarzenia…" : "Brak transmisji w najbliższym czasie.").font(.system(size: 13)).foregroundStyle(M.soft) }
            ForEach(sport) { e in
                Button { events.play(e) } label: {
                    HStack(spacing: 10) {
                        if e.start <= Date() {
                            Text("NA ŻYWO").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 5).fill(W.live))
                        } else {
                            Text(hm(e.start)).font(.system(size: 12, weight: .heavy)).monospacedDigit().foregroundStyle(M.gold)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                            Text(sportLine(e)).font(.system(size: 12)).opacity(0.7).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .buttonStyle(MRow())
            }
            Button("Wszystkie wydarzenia") { ui.section = .events }.buttonStyle(MButton()).padding(.top, 4)
        }
    }
    private func sportLine(_ e: LiveEvent) -> String {
        var t = e.detail.isEmpty ? "" : e.detail + " · "
        t += (events.bestSource(e) ?? e.channels.first)?.name ?? ""
        if e.channels.count > 1 { t += " · źródeł: \(e.channels.count)" }
        return t
    }

    private var livePanel: some View {
        let favs = favChannels
        let list = Array((favs.isEmpty ? recentChannels : favs).prefix(7))
        return panel(favs.isEmpty ? "OSTATNIO OGLĄDANE KANAŁY" : "ULUBIONE KANAŁY") {
            if list.isEmpty { Text("Dodaj kanały do ulubionych: prawy przycisk myszy na kanale w Live TV.").font(.system(size: 13)).foregroundStyle(M.soft) }
            ForEach(list) { ch in
                MacChannelRow(ch: ch, name: ch.name, playing: false) { ui.section = .live; ui.playLive(ch, in: list, full: false) }
            }
        }
    }

    private var continuePanel: some View {
        let items = continueItems
        return panel("KONTYNUUJ OGLĄDANIE") {
            if items.isEmpty { Text("Tu pojawią się rozpoczęte filmy i odcinki.").font(.system(size: 13)).foregroundStyle(M.soft) }
            ForEach(items, id: \.key) { r in
                Button { resume(r) } label: {
                    HStack(spacing: 12) {
                        Color(hex: "#2C3646").frame(width: 96, height: 54)
                            .overlay { ArtImage(url: r.image, name: r.name, kind: r.season != nil ? "s" : "m", maxPixel: 300) }
                            .clipped()
                            .overlay(alignment: .bottomLeading) { Rectangle().fill(M.gold).frame(width: 96 * CGFloat(store.progress(r.key)), height: 4) }
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cleanTitle(r.name).title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                            Text(subtitle(r)).font(.system(size: 12)).opacity(0.7).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .buttonStyle(MRow())
            }
        }
    }
    private func subtitle(_ r: Store.RecentVod) -> String {
        let pos = store.resume[r.key] ?? 0, len = store.lengths[r.key] ?? 0
        let time = len > 0 ? "\(clock(pos)) z \(clock(len))" : clock(pos)
        if let s = r.season, let e = r.episode { return "S\(s) · O\(e) · \(time)" }
        return "Film · \(time)"
    }
    private func resume(_ r: Store.RecentVod) {
        guard let url = URL(string: r.url) else { return }
        PlayerModel.shared.playVOD(url: url, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image)
    }

    private var newPanel: some View {
        panel("NOWOŚCI · FILMY I SERIALE Z TWOICH LIST") {
            if newest.isEmpty { Text(lib.vodLoaded ? "Brak nowości." : "Wczytuję filmy i seriale…").font(.system(size: 13)).foregroundStyle(M.soft) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124, maximum: 170), spacing: 14)], spacing: 14) {
                ForEach(newest, id: \.self) { it in
                    Button { open(it) } label: { MPoster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind) }.buttonStyle(.plain)
                }
            }
        }
    }
    private func open(_ it: MediaItem) {
        if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
    }

    /// najnowsze filmy i seriale z widocznych kategorii, na zmianę film i serial
    private func rebuildNewest() async {
        guard lib.vodLoaded else { newest = []; return }
        let hm = hiddenMovieCats, hs = hiddenSeriesCats
        let mbc = lib.moviesByCat, sbc = lib.seriesByCat
        let out: [MediaItem] = await Task.detached(priority: .utility) {
            var ms: [Movie] = []
            for (cat, arr) in mbc where !hm.contains(cat) { ms.append(contentsOf: arr.sorted { $0.added > $1.added }.prefix(8)) }
            var ss: [Series] = []
            for (cat, arr) in sbc where !hs.contains(cat) { ss.append(contentsOf: arr.sorted { $0.modified > $1.modified }.prefix(8)) }
            let m = ms.sorted { $0.added > $1.added }.prefix(8).map { MediaItem($0) }
            let s = ss.sorted { $0.modified > $1.modified }.prefix(8).map { MediaItem($0) }
            var mixed: [MediaItem] = []
            var seen = Set<String>()
            for i in 0..<max(m.count, s.count) {
                if i < m.count, seen.insert("m\(m[i].id)").inserted { mixed.append(m[i]) }
                if i < s.count, seen.insert("s\(s[i].id)").inserted { mixed.append(s[i]) }
            }
            return Array(mixed.prefix(14))
        }.value
        newest = out
    }
}
