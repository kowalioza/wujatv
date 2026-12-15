import SwiftUI

// MARK: - Start: dynamiczny baner i poziome półki (kanały, kontynuuj, sport, nowości)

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
    private func sportTitle(_ l: [LiveEvent]) -> String { l.contains { $0.start <= Date() } ? "NA ŻYWO TERAZ · SPORT" : "SPORT DZIŚ" }
    private func sportLine(_ e: LiveEvent) -> String {
        var t = e.detail.isEmpty ? "" : e.detail + " · "
        t += (events.bestSource(e) ?? e.channels.first)?.name ?? ""
        if e.channels.count > 1 { t += " · źródeł: \(e.channels.count)" }
        return t
    }
    /// trwające wydarzenia, potem najbliższe dzisiejsze
    private var sportNow: [LiveEvent] {
        let now = Date()
        let live = events.events.filter { $0.start <= now && $0.end > now && !$0.channels.isEmpty }
        let next = events.events.filter { $0.start > now && Calendar.current.isDateInToday($0.start) && !$0.channels.isEmpty }.sorted { $0.start < $1.start }
        return Array((live + next).prefix(live.count >= 4 ? 4 : 3))
    }
    /// nowości tylko z „moich” kategorii (tych, które nie są ukryte w edycji list Filmy/Seriale): na zmianę film i serial
    @State private var newest: [MediaItem] = []
    @State private var newestReady = false
    private var hiddenMovieCats: Set<String> { store.edit(store.editKey("vod", "cats")).hidden }
    private var hiddenSeriesCats: Set<String> { store.edit(store.editKey("series", "cats")).hidden }
    /// zmienia się, gdy wczytają się filmy/seriale albo zmieni się zestaw ukrytych kategorii
    private var newestKey: String {
        "\(lib.vodLoaded)|\(lib.movies.count)|\(lib.series.count)|\(hiddenMovieCats.sorted().joined(separator: ","))|\(hiddenSeriesCats.sorted().joined(separator: ","))"
    }
    private func rebuildNewest() async {
        guard lib.vodLoaded else { newest = []; newestReady = false; return }
        let hm = hiddenMovieCats, hs = hiddenSeriesCats
        let mbc = lib.moviesByCat, sbc = lib.seriesByCat
        // najnowsze 6 filmów i 6 seriali z widocznych kategorii – jedno przejście bez sortowania całej biblioteki, poza głównym wątkiem
        let out: [MediaItem] = await Task.detached(priority: .utility) {
            func top<T>(_ groups: [String: [T]], hidden: Set<String>, key: (T) -> Double) -> [T] {
                var best: [T] = []
                for (cat, arr) in groups where !hidden.contains(cat) {
                    for x in arr where best.count < 6 || key(x) > key(best[best.count - 1]) {
                        let i = best.firstIndex { key(x) > key($0) } ?? best.count
                        best.insert(x, at: i)
                        if best.count > 6 { best.removeLast() }
                    }
                }
                return best
            }
            let m = top(mbc, hidden: hm, key: { $0.added }).map(MediaItem.init)
            let s = top(sbc, hidden: hs, key: { $0.modified }).map(MediaItem.init)
            var mixed: [MediaItem] = []
            for i in 0..<max(m.count, s.count) {
                if i < m.count { mixed.append(m[i]) }
                if i < s.count { mixed.append(s[i]) }
            }
            return Array(mixed.prefix(9))
        }.value
        newest = out; newestReady = true
    }

    /// wybór sezonu / źródła z banera (ten sam ekran co w Wydarzeniach)
    @State private var pick: LiveEvent?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                hero
                channelsShelf
                continueShelf
                sportShelf
                newShelf
            }
            .padding(.bottom, 60)
        }
        .scrollClipDisabled()
        .fullScreenCover(item: $movieOpen) { m in MovieDetail(m: m).environmentObject(store) }
        .fullScreenCover(item: $seriesOpen) { s in SeriesDetail(s: s).environmentObject(store) }
        .fullScreenCover(item: $pick) { e in EventSourcesView(event: e) { pick = nil } }
        // nowości: filmy i seriale dopiero po chwili i tylko, gdy nic nie gra (mniej pamięci przy Live TV)
        .task { try? await Task.sleep(nanoseconds: 8_000_000_000); if PlayerModel.shared.kind == .none { await lib.ensureVOD() } }
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await events.refresh() }
        .task(id: newestKey) { await rebuildNewest() }
    }

    // MARK: baner (dynamiczny: trwające wydarzenie → dzisiejsze wydarzenie → wznowienie → kanał → Live TV)
    private enum Hero { case event(LiveEvent, Bool), resume(Store.RecentVod), channel(Channel, [Channel]), none }
    private var heroKind: Hero {
        let now = Date()
        if let e = events.events.first(where: { $0.start <= now && $0.end > now && !$0.channels.isEmpty }) { return .event(e, true) }
        if let e = events.events.filter({ $0.start > now && Calendar.current.isDateInToday($0.start) && !$0.channels.isEmpty }).min(by: { $0.start < $1.start }) { return .event(e, false) }
        if let r = continueItems.first { return .resume(r) }
        let favs = favChannels
        let list = favs.isEmpty ? recentChannels : favs
        if let c = list.first { return .channel(c, list) }
        return .none
    }

    private var hero: some View {
        let h = heroKind
        return ZStack(alignment: .topLeading) {
            heroVisual(h)
                .frame(width: 1180, height: 640)
                .clipped()
                .overlay(LinearGradient(stops: [.init(color: TV.bg, location: 0), .init(color: TV.bg.opacity(0.55), location: 0.32), .init(color: TV.bg.opacity(0), location: 0.7)],
                                        startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [TV.bg.opacity(0), TV.bg], startPoint: .center, endPoint: .bottom))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 18) {
                heroInfo(h)
            }
            .frame(maxWidth: 1020, alignment: .leading)
            .padding(.leading, TV.marginH).padding(.top, 176)
            .focusSection()
        }
        .frame(height: 600, alignment: .top)
    }

    @ViewBuilder private func heroVisual(_ h: Hero) -> some View {
        switch h {
        case .event(let e, _):
            // brak grafik wydarzeń od dostawcy: ciemne tło, poświata i powiększone logo stacji
            ZStack {
                RadialGradient(colors: [TV.gold.opacity(0.16), TV.bg.opacity(0)], center: .center, startRadius: 10, endRadius: 520)
                if let ch = events.bestSource(e) ?? e.channels.first {
                    Logo(url: ch.icon, name: ch.name, inset: 0.1, radius: 28).frame(width: 520, height: 292)
                        .shadow(color: .black.opacity(0.5), radius: 40, y: 20).offset(x: 120, y: -10)
                }
            }
        case .resume(let r):
            ArtImage(url: r.image, name: r.name, kind: r.season != nil ? "s" : "m", maxPixel: 1400)
        case .channel(let c, _):
            ZStack {
                RadialGradient(colors: [TV.gold.opacity(0.14), TV.bg.opacity(0)], center: .center, startRadius: 10, endRadius: 520)
                Logo(url: c.icon, name: c.name, inset: 0.1, radius: 28).frame(width: 520, height: 292)
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 20).offset(x: 120, y: -10)
            }
        case .none:
            RadialGradient(colors: [TV.gold.opacity(0.14), TV.bg.opacity(0)], center: .center, startRadius: 10, endRadius: 520)
        }
    }

    @ViewBuilder private func heroInfo(_ h: Hero) -> some View {
        switch h {
        case .event(let e, let live):
            let ch = events.bestSource(e) ?? e.channels.first
            HStack(spacing: 18) {
                if live { TVLiveBadge() } else { TVLiveBadge(text: "DZIŚ \(hm(e.start))", color: TV.goldDeep) }
                if let c = ch { Text(c.name).font(.system(size: 28, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1) }
                if let c = ch, nameTags(c.name).contains("4K") { TVTag("4K") }
            }
            Text(e.title).font(TVFont.hero).foregroundStyle(TV.text).lineLimit(2).minimumScaleFactor(0.6)
            Text(([e.badge, e.detail, "\(hm(e.start)) – \(hm(e.end))", e.channels.count > 1 ? plSources(e.channels.count) : ""]).filter { !$0.isEmpty }.joined(separator: "   •   "))
                .font(.system(size: 30)).foregroundStyle(TV.text2).lineLimit(1)
            HStack(spacing: 20) {
                if live {
                    Button { events.play(e) } label: { Label("Oglądaj teraz", systemImage: "play.fill") }.buttonStyle(TVButtonStyle(kind: .light, size: 30))
                    if e.channels.count > 1 { Button { pick = e } label: { Label("Wybierz źródło", systemImage: "square.stack.3d.up") }.buttonStyle(TVButtonStyle(size: 28)) }
                } else {
                    Button { events.toggleReminder(e) } label: {
                        Label(events.reminders[e.id] != nil ? "Usuń przypomnienie" : "Przypomnij", systemImage: events.reminders[e.id] != nil ? "bell.slash" : "bell")
                    }.buttonStyle(TVButtonStyle(kind: .light, size: 30))
                }
                Button { nav.section = .events } label: { Text("Wszystkie wydarzenia") }.buttonStyle(TVButtonStyle(size: 28))
            }
            .padding(.top, 14)
        case .resume(let r):
            TVEyebrow(r.season != nil ? "Kontynuuj serial" : "Kontynuuj film")
            Text(cleanTitle(r.name).title).font(TVFont.hero).foregroundStyle(TV.text).lineLimit(2).minimumScaleFactor(0.6)
            Text(subtitle(r)).font(.system(size: 30)).foregroundStyle(TV.text2).lineLimit(1)
            TVProgressBar(value: store.progress(r.key), height: 6).frame(width: 520).padding(.top, 4)
            Button { resume(r) } label: { Label("Wznów", systemImage: "play.fill") }.buttonStyle(TVButtonStyle(kind: .light, size: 30)).padding(.top, 14)
        case .channel(let c, let list):
            HStack(spacing: 18) {
                TVLiveBadge()
                Text(c.name).font(.system(size: 28, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1)
            }
            HeroNow(ch: c)
            Button { PlayerModel.shared.playLive(c, in: list) } label: { Label("Oglądaj teraz", systemImage: "play.fill") }
                .buttonStyle(TVButtonStyle(kind: .light, size: 30)).padding(.top, 14)
        case .none:
            TVEyebrow("BynioTV")
            Text("Telewizja pod ręką").font(TVFont.hero).foregroundStyle(TV.text)
            Text("Dodaj kanały do ulubionych: przytrzymaj OK na kanale w Live TV.").font(.system(size: 28)).foregroundStyle(TV.text2)
            Button { nav.liveCat = nil; nav.section = .live } label: { Label("Przejdź do Live TV", systemImage: "play.tv") }
                .buttonStyle(TVButtonStyle(kind: .light, size: 30)).padding(.top, 14)
        }
    }

    // MARK: półki
    @ViewBuilder private var channelsShelf: some View {
        let favs = favChannels
        let list = favs.isEmpty ? recentChannels : favs
        TVShelf(title: favs.isEmpty ? "Ostatnio oglądane kanały" : "Ulubione kanały", action: "Wszystkie", onAction: { nav.liveCat = nil; nav.section = .live }) {
            if list.isEmpty {
                Text("Dodaj kanały do ulubionych: przytrzymaj OK na kanale w Live TV.").font(.system(size: 24)).foregroundStyle(TV.text2).frame(height: 206)
            }
            ForEach(list) { ch in
                Button { PlayerModel.shared.playLive(ch, in: list) } label: { TVChannelTile(ch: ch) }
                    .buttonStyle(TVCardStyle())
            }
        }
    }

    @ViewBuilder private var continueShelf: some View {
        let items = continueItems
        TVShelf(title: "Kontynuuj oglądanie") {
            if items.isEmpty {
                Text("Tu pojawią się rozpoczęte filmy i odcinki.").font(.system(size: 24)).foregroundStyle(TV.text2).frame(height: 120)
            }
            ForEach(items, id: \.key) { r in
                Button { resume(r) } label: {
                    TVWideCard(title: cleanTitle(r.name).title, image: r.image, kind: r.season != nil ? "s" : "m", subtitle: subtitle(r), progress: store.progress(r.key))
                }
                .buttonStyle(TVCardStyle())
            }
        }
    }

    @ViewBuilder private var sportShelf: some View {
        let sport = sportNow
        if !sport.isEmpty {
            TVShelf(title: sport.contains { $0.start <= Date() } ? "Sport na żywo" : "Sport dziś", action: "Wydarzenia", onAction: { nav.section = .events }) {
                ForEach(sport) { e in
                    Button { events.play(e) } label: { sportCard(e) }.buttonStyle(TVCardStyle())
                }
            }
        }
    }

    private func sportCard(_ e: LiveEvent) -> some View {
        let live = e.start <= Date()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                if live { TVLiveBadge(size: 19) } else { Text(hm(e.start)).font(.system(size: 26, weight: .bold)).monospacedDigit().foregroundStyle(TV.gold) }
                Spacer()
                if let ch = events.bestSource(e) ?? e.channels.first { Logo(url: ch.icon, name: ch.name, inset: 0.08).frame(width: 96, height: 54) }
            }
            Text(e.title).font(.system(size: 28, weight: .semibold)).foregroundStyle(TV.text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Text(sportLine(e)).font(.system(size: 21)).foregroundStyle(TV.text2).lineLimit(1)
            if live { TVProgressBar(value: Date().timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)), height: 5) }
        }
        .padding(22)
        .frame(width: 440, height: 236, alignment: .topLeading)
        .tvSurface()
    }

    @ViewBuilder private var newShelf: some View {
        TVShelf(title: "Nowości – filmy i seriale", action: "Filmy", onAction: { nav.section = .vod }) {
            if !lib.vodLoaded || !newestReady {
                HStack(spacing: 14) { ProgressView(); Text("Wczytuję nowości…").foregroundStyle(TV.text2) }.frame(height: 200)
            } else if newest.isEmpty {
                Text("Brak nowości w Twoich kategoriach – pokazywane są tylko kategorie, które nie są ukryte w edycji list Filmy i Seriale.")
                    .font(.system(size: 22)).foregroundStyle(TV.text2).frame(width: 1400, alignment: .leading)
            } else {
                ForEach(newest) { it in
                    Button {
                        if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
                    } label: {
                        TVPoster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind, fav: store.isFav(it.favKey, String(it.id)), width: 220)
                    }
                    .buttonStyle(TVCardStyle(radius: 20))
                }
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
        if len > pos { return "Film · jeszcze \(max(1, Int((len - pos) / 60))) min" }
        return "Film · " + clock(pos) + (len > 0 ? " z " + clock(len) : "")
    }
    private func resume(_ r: Store.RecentVod) {
        guard let u = URL(string: r.url) else { return }
        PlayerModel.shared.playVOD(url: u, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image)
    }
}

/// Bieżąca audycja kanału w banerze Startu.
private struct HeroNow: View {
    let ch: Channel
    @State private var now: EpgItem?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(now?.title ?? ch.name).font(TVFont.hero).foregroundStyle(TV.text).lineLimit(2).minimumScaleFactor(0.6)
            if let e = now {
                Text("\(hm(e.start)) – \(hm(e.end))").font(.system(size: 30)).monospacedDigit().foregroundStyle(TV.text2)
                TVProgressBar(value: tvProgress(e), height: 6).frame(width: 520)
            }
        }
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}
