import SwiftUI

/// Okładka 2:3 z oceną i paskiem postępu (rozmiar dopasowuje się do siatki).
struct MPoster: View {
    let title: String
    let icon: String?
    var rating: String? = nil
    var kind: String? = nil
    var fav = false
    var progress: Double = 0
    /// podpis pod okładką (w oknie szczegółów okładka jest bez podpisu)
    var caption = true
    @State private var chips: [(String, String)] = []
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    ZStack {
                        LinearGradient(colors: [Color(hex: "#24252D"), Color(hex: "#16171C")], startPoint: .top, endPoint: .bottom)
                        Text(cleanTitle(title).title).font(.system(size: 12, weight: .semibold)).foregroundStyle(M.text3).multilineTextAlignment(.center).padding(10)
                        ArtImage(url: icon, name: title, kind: kind, maxPixel: 400)
                    }
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    if progress > 0 {
                        MProgress(value: progress, height: 4, track: Color.black.opacity(0.55)).padding(.horizontal, 8).padding(.bottom, 8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if fav {
                        Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(M.gold)
                            .frame(width: 22, height: 22).background(Circle().fill(Color.black.opacity(0.7))).padding(7)
                    }
                }
                .overlay(alignment: .topLeading) { badge.padding(7) }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hover ? Color.white.opacity(0.55) : Color.white.opacity(0.06), lineWidth: hover ? 1.5 : 1))
                .shadow(color: .black.opacity(hover ? 0.5 : 0.25), radius: hover ? 16 : 8, y: hover ? 10 : 4)
                .scaleEffect(hover && !reduce ? 1.02 : 1)
            if caption {
                Text(cleanTitle(title).title).font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(hover ? M.text : Color(hex: "#D6D6DC"))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(MMotion.ease(reduce), value: hover)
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
        (Text(a + " ").foregroundColor(M.gold) + Text(b).foregroundColor(M.text)).font(.system(size: 10.5, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.78)))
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
    @Environment(\.macCompact) private var compact
    @State private var movieOpen: Movie?
    @State private var seriesOpen: Series?
    @State private var newest: [MediaItem] = []
    @State private var sources: LiveEvent?
    @State private var heroNow: EpgItem?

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
    /// kanał w banerze, gdy nie ma wydarzenia: ostatnio oglądany, a bez historii – pierwszy ulubiony
    private var heroChannel: Channel? { recentChannels.first ?? favChannels.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                hero
                favsSection
                continueSection
                soonSection
                newSection
            }
            .padding(.horizontal, compact ? 24 : 36).padding(.top, 2).padding(.bottom, 32)
        }
        .modifier(MacDetailSheets(movie: $movieOpen, series: $seriesOpen))
        .sheet(item: $sources) { e in MacEventSources(event: e) { sources = nil } }
        .task { try? await Task.sleep(nanoseconds: 4_000_000_000); if PlayerModel.shared.kind == .none { await lib.ensureVOD() } }
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await events.refresh() }
        .task(id: newestKey) { await rebuildNewest() }
        .task(id: heroChannel?.id) {
            heroNow = nil
            guard let c = heroChannel else { return }
            heroNow = await NowEpg.shared.get(c.id)
        }
    }

    // MARK: baner

    /// Wyróżniony baner: trwające wydarzenie, najbliższa transmisja, ostatnio oglądany (albo ulubiony) kanał, a bez danych – przejście do Live TV.
    @ViewBuilder private var hero: some View {
        let now = Date()
        if let e = sportNow.first {
            let live = e.start <= now
            let ch = events.bestSource(e) ?? e.channels.first
            let reminded = events.reminders[e.id] != nil
            heroCard(badge: live ? "NA ŻYWO" : "DZIŚ · \(hm(e.start))", red: live,
                     source: [ch?.name ?? "", e.badge].filter { !$0.isEmpty }.joined(separator: " · "),
                     title: e.title,
                     meta: [e.detail, "\(hm(e.start)) – \(hm(e.end))", e.channels.count > 1 ? "źródeł: \(e.channels.count)" : ""].filter { !$0.isEmpty },
                     span: live ? (e.start, e.end) : nil,
                     logo: ch,
                     primary: live ? ("Oglądaj teraz", "play.fill") : (reminded ? ("Usuń przypomnienie", "bell.slash.fill") : ("Ustaw przypomnienie", "bell.fill")),
                     action: { if live { events.play(e) } else { events.toggleReminder(e) } }) {
                if live && e.channels.count > 1 {
                    Button { sources = e } label: { Label("Wybierz źródło", systemImage: "list.bullet") }.buttonStyle(MButton(.secondary, large: true))
                }
                Button { ui.section = .events } label: { Text("Wszystkie wydarzenia") }.buttonStyle(MButton(.quiet, large: true))
            }
        } else if let ch = heroChannel {
            let fromHistory = recentChannels.first != nil
            let fav = store.isFav("live", String(ch.id))
            heroCard(badge: fromHistory ? "OSTATNIO OGLĄDANE" : "ULUBIONY KANAŁ", red: false,
                     source: "Live TV",
                     title: ch.name,
                     meta: heroNow.map { ["\($0.title)", "\(hm($0.start)) – \(hm($0.end))"] } ?? [],
                     span: heroNow.map { ($0.start, $0.end) },
                     logo: ch,
                     primary: (fromHistory ? "Wróć do oglądania" : "Oglądaj teraz", "play.fill"),
                     action: {
                        ui.section = .live
                        ui.playLive(ch, in: lib.chByCat[ch.catId] ?? [ch], full: false)
                     }) {
                Button { store.toggleFav("live", String(ch.id)) } label: { Image(systemName: fav ? "heart.fill" : "heart") }
                    .buttonStyle(MIconButton(size: 46, tint: fav ? M.gold : nil)).help(fav ? "Usuń z ulubionych" : "Dodaj do ulubionych")
            }
        } else {
            heroCard(badge: "LIVE TV", red: false, source: "BynioTV", title: "Wybierz kanał",
                     meta: ["Kanały, wydarzenia sportowe, filmy i seriale z Twoich list"], span: nil, logo: nil,
                     primary: ("Przejdź do Live TV", "tv"), action: { ui.section = .live }) { EmptyView() }
        }
    }

    private func heroCard<Extra: View>(badge: String, red: Bool, source: String, title: String, meta: [String], span: (Date, Date)?, logo: Channel?,
                                       primary: (String, String), action: @escaping () -> Void, @ViewBuilder extra: () -> Extra) -> some View {
        ZStack(alignment: .leading) {
            MStageBackground()
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
            // grafika po prawej: logo kanału (dostawca nie daje kadrów audycji) albo logo BynioTV
            Group {
                if let ch = logo {
                    Logo(url: ch.icon, name: ch.name, inset: 0.12, radius: 22)
                        .frame(width: compact ? 230 : 300, height: compact ? 130 : 170)
                        .shadow(color: .black.opacity(0.55), radius: 30, y: 16)
                } else {
                    Image("Logo").resizable().scaledToFit().frame(width: compact ? 170 : 220).opacity(0.92)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .padding(.trailing, compact ? 36 : 64)
            .allowsHitTesting(false)
            LinearGradient(stops: [.init(color: Color.black.opacity(0.55), location: 0), .init(color: Color.black.opacity(0.15), location: 0.55), .init(color: .clear, location: 0.8)],
                           startPoint: .leading, endPoint: .trailing)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    MLiveBadge(text: badge, red: red)
                    Text(source).font(.system(size: 14, weight: .medium)).foregroundStyle(M.text).lineLimit(1)
                }
                Text(title).font(.system(size: compact ? 36 : 46, weight: .bold)).tracking(-0.8).foregroundStyle(M.text)
                    .lineLimit(2).minimumScaleFactor(0.65).multilineTextAlignment(.leading)
                if !meta.isEmpty {
                    Text(meta.joined(separator: "  ·  ")).font(.system(size: 14)).foregroundStyle(Color(hex: "#D6D6DC")).lineLimit(1)
                }
                if let s = span {
                    TimelineView(.periodic(from: .now, by: 30)) { c in
                        let left = max(0, Int(s.1.timeIntervalSince(c.date) / 60))
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("\(hm(s.0)) – \(hm(s.1))").monospacedDigit()
                                Spacer()
                                Text("Pozostało \(left) min")
                            }
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(M.text2)
                            MProgress(value: c.date.timeIntervalSince(s.0) / max(1, s.1.timeIntervalSince(s.0)), height: 4)
                        }
                    }
                    .frame(maxWidth: 380)
                }
                HStack(spacing: 10) {
                    Button(action: action) { Label(primary.0, systemImage: primary.1) }.buttonStyle(MButton(.primary, large: true))
                    extra()
                }
                .padding(.top, 6)
            }
            .padding(.leading, compact ? 32 : 44).padding(.trailing, compact ? 280 : 380).padding(.vertical, 30)
        }
        .frame(height: compact ? 300 : 360)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }

    // MARK: sekcje

    @ViewBuilder private var favsSection: some View {
        let favs = favChannels
        let list = Array((favs.isEmpty ? recentChannels : favs).prefix(12))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                MSectionHeader(title: favs.isEmpty ? "Ostatnio oglądane kanały" : "Ulubione kanały", action: "Zobacz wszystko") { ui.section = .live }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 196, maximum: 280), spacing: 16)], alignment: .leading, spacing: 16) {
                    ForEach(list) { ch in
                        MacChannelTile(ch: ch) { ui.section = .live; ui.playLive(ch, in: list, full: false) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var continueSection: some View {
        let items = continueItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                MSectionHeader(title: "Kontynuuj oglądanie")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 236, maximum: 340), spacing: 16)], alignment: .leading, spacing: 18) {
                    ForEach(items, id: \.key) { r in continueCard(r) }
                }
            }
        }
    }

    private func continueCard(_ r: Store.RecentVod) -> some View {
        let prog = store.progress(r.key)
        let pos = store.resume[r.key] ?? 0, len = store.lengths[r.key] ?? 0
        return Button { resume(r) } label: {
            VStack(alignment: .leading, spacing: 9) {
                Color(hex: "#1C1D24").aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { ArtImage(url: r.image, name: r.name, kind: r.season != nil ? "s" : "m", maxPixel: 500) }
                    .clipped()
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, Color.black.opacity(0.65)], startPoint: .top, endPoint: .bottom).frame(height: 56)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if len > pos, len > 0 {
                            Text("Jeszcze \(max(1, Int((len - pos) / 60))) min").font(.system(size: 11, weight: .semibold)).foregroundStyle(M.text)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.7)))
                                .padding(.trailing, 10).padding(.bottom, 12)
                        }
                    }
                    .overlay(alignment: .bottom) { MProgress(value: prog, height: 4, track: Color.white.opacity(0.22)) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(cleanTitle(r.name).title).font(MFont.cardTitle).foregroundStyle(M.text).lineLimit(1)
                    Text(subtitle(r)).font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
        }
        .buttonStyle(MPlain())
        .help("Wznów oglądanie")
    }

    @ViewBuilder private var soonSection: some View {
        let now = Date()
        let soon = Array(events.events.filter { $0.start > now && !$0.channels.isEmpty }.sorted { $0.start < $1.start }.prefix(3))
        VStack(alignment: .leading, spacing: 14) {
            MSectionHeader(title: "Za chwilę", action: "Wszystkie wydarzenia") { ui.section = .events }
            if soon.isEmpty {
                Text(events.loading ? "Wczytuję wydarzenia…" : "Brak nadchodzących transmisji.").font(MFont.meta).foregroundStyle(M.text2)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 16)], alignment: .leading, spacing: 16) {
                    ForEach(soon) { e in soonCard(e) }
                }
            }
        }
    }

    private func soonCard(_ e: LiveEvent) -> some View {
        let reminded = events.reminders[e.id] != nil
        let ch = events.bestSource(e) ?? e.channels.first
        return Button { events.toggleReminder(e) } label: {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 2) {
                    Text(hm(e.start)).font(.system(size: 18, weight: .semibold)).monospacedDigit().foregroundStyle(M.goldHi)
                    Text(Calendar.current.isDateInToday(e.start) ? "dziś" : "jutro").font(.system(size: 11)).foregroundStyle(M.text3)
                }
                .frame(width: 58)
                VStack(alignment: .leading, spacing: 6) {
                    if !e.badge.isEmpty { Text(e.badge.uppercased()).font(MFont.caps).tracking(1).foregroundStyle(M.text3).lineLimit(1) }
                    Text(e.title).font(MFont.cardTitle).foregroundStyle(M.text).lineLimit(2).multilineTextAlignment(.leading)
                    if let c = ch {
                        HStack(spacing: 8) {
                            Logo(url: c.icon, name: c.name, radius: 5).frame(width: 38, height: 22)
                            Text(c.name).font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: reminded ? "bell.fill" : "bell").font(.system(size: 13)).foregroundStyle(reminded ? M.gold : M.text3)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(MCardButton())
        .help(reminded ? "Przypomnienie ustawione – kliknij, aby usunąć" : "Kliknij, aby przypomnieć")
    }

    private var newSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MSectionHeader(title: "Nowości z Twoich list", action: "Filmy") { ui.section = .vod }
            if newest.isEmpty { Text(lib.vodLoaded ? "Brak nowości." : "Wczytuję filmy i seriale…").font(MFont.meta).foregroundStyle(M.text2) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 186), spacing: 18)], alignment: .leading, spacing: 22) {
                ForEach(newest, id: \.self) { it in
                    Button { open(it) } label: { MPoster(title: it.name, icon: it.icon, rating: it.rating, kind: it.kind) }.buttonStyle(MPlain())
                }
            }
        }
    }
    private func open(_ it: MediaItem) {
        if it.series { seriesOpen = lib.series.first { $0.id == it.id } } else { movieOpen = lib.movieById[it.id] }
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

/// Kafel kanału: logo, bieżąca audycja z godzinami emisji i postępem.
struct MacChannelTile: View {
    let ch: Channel
    let action: () -> Void
    @State private var now: EpgItem?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Logo(url: ch.icon, name: ch.name, inset: 0.08, radius: 8).frame(width: 104, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(now?.title ?? ch.name).font(MFont.cardTitle).foregroundStyle(M.text).lineLimit(1)
                    Text(now.map { "\(hm($0.start)) – \(hm($0.end))" } ?? ch.name).font(.system(size: 12)).foregroundStyle(M.text2).monospacedDigit().lineLimit(1)
                }
                if let e = now { MTimeProgress(start: e.start, end: e.end) } else { Color.clear.frame(height: 3) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MCardButton())
        .help("Oglądaj \(ch.name)")
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}
