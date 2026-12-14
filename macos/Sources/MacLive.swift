import SwiftUI

/// Live TV: lista kanałów (kategorie u góry) i obok odtwarzacz z programem. Klik = kanał gra obok listy,
/// drugi klik w ten sam kanał, dwuklik w obraz albo F = pełny ekran.
struct MacLive: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var player = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @ObservedObject var ui = MacUI.shared
    @AppStorage("macLiveCat") private var cat = "*all"
    @State private var q = ""
    @State private var shown: [Channel] = []
    @State private var rows: [NumRow] = []
    @State private var more = 0
    @State private var building = false
    @State private var epg: [EpgItem] = []

    private var chKey: String { store.editKey("live", "ch") }
    private var ordKey: String { store.editKey("live", "ord:\(cat)") }
    private var lastWatched: Channel? { store.lastChannel[store.currentId ?? "-"].flatMap { lib.chById[$0] } }
    /// kanał pokazany po prawej: grający, a gdy nic nie gra – ostatnio oglądany
    private var current: Channel? { player.kind == .live ? player.channel : lastWatched }
    private var cats: [Category] { store.apply(store.editKey("live", "cats"), lib.liveCats, id: { $0.id }, showHidden: false) }
    private func name(_ c: Channel) -> String { store.edit(chKey).names[String(c.id)] ?? c.name }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            catColumn.frame(width: 200)
            Rectangle().fill(Color(hex: "#26262E")).frame(width: 1)
            listColumn.frame(width: 340)
            Rectangle().fill(Color(hex: "#26262E")).frame(width: 1)
            ScrollView { playerColumn.padding(18) }
        }
        .padding(.top, 28)
        .task(id: "\(cat)|\(q)|\(lib.channels.count)|\(store.editsVersion)") { await rebuild() }
        .task(id: current?.id) {
            epg = []
            guard let c = current else { return }
            let e = await GuideEpg.shared.get(c)
            if !Task.isCancelled { epg = e.filter { $0.end > Date() } }
        }
    }

    // MARK: lista
    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(catTitle).font(.system(size: 20, weight: .heavy)).lineLimit(1)
                Spacer()
                Text("\(shown.count) kanałów").font(.system(size: 12)).foregroundStyle(M.dim)
            }
            TextField("Szukaj kanału…", text: $q)
                .textFieldStyle(.plain).font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.row))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
            if let e = lib.error {
                Text("Nie udało się wczytać list: \(e)").font(.system(size: 12)).foregroundStyle(W.bad)
                Button("Spróbuj ponownie") { Task { await lib.load(force: true) } }.buttonStyle(MButton())
            }
            if rows.isEmpty {
                if lib.loading || building { ProgressView().frame(maxWidth: .infinity).padding(30) }
                else { Text(cat == "*fav" ? "Brak ulubionych kanałów. Kliknij kanał prawym przyciskiem i wybierz „Dodaj do ulubionych”." : "Brak kanałów").font(.system(size: 13)).foregroundStyle(M.soft).padding(.top, 20) }
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(rows) { row in
                            MacChannelRow(ch: row.ch, name: name(row.ch), playing: player.kind == .live && player.channel?.id == row.ch.id) { tap(row.ch) }
                                .contextMenu { menu(row.ch) }
                                .id(row.ch.id)
                        }
                        if more > 0 { Text("…i jeszcze \(more) kanałów – wybierz kategorię albo użyj wyszukiwania").font(.system(size: 12)).foregroundStyle(M.dim).padding(12) }
                    }
                }
                .onAppear { if let id = current?.id { sv.scrollTo(id, anchor: .center) } }
                .onChange(of: player.channel?.id) { id in if let id = id { withAnimation { sv.scrollTo(id, anchor: .center) } } }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    /// kategorie w kolumnie (jak na Apple TV): Wszystkie, Ulubione, potem kategorie konta w ustawionej kolejności
    private var catColumn: some View {
        ScrollViewReader { sv in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    MLabel("KATEGORIE").padding(.horizontal, 10).padding(.bottom, 6)
                    catRow("Wszystkie kanały", "*all", lib.channels.count)
                    catRow("Ulubione", "*fav", (store.favs[store.key("live")] ?? []).count)
                    ForEach(cats) { c in catRow(store.name(store.editKey("live", "cats"), c.id, c.name), c.id, lib.liveCounts[c.id] ?? 0).id(c.id) }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
            .onAppear { sv.scrollTo(cat, anchor: .center) }
        }
    }
    private var catTitle: String {
        switch cat {
        case "*all": return "Wszystkie kanały"
        case "*fav": return "Ulubione"
        default: return lib.liveCats.first { $0.id == cat }.map { store.name(store.editKey("live", "cats"), $0.id, $0.name) } ?? "Kanały"
        }
    }
    private func catRow(_ t: String, _ id: String, _ n: Int) -> some View {
        Button { cat = id } label: {
            HStack {
                Text(t).font(.system(size: 13, weight: cat == id ? .bold : .medium)).lineLimit(1)
                Spacer()
                Text("\(n)").font(.system(size: 11)).opacity(0.6)
            }
            .padding(.horizontal, 10).frame(height: 30)
        }
        .buttonStyle(MRow(selected: cat == id, radius: 7))
        .contextMenu { if id.first != "*" { Button("Ukryj kategorię") { store.toggleHidden(store.editKey("live", "cats"), id); if cat == id { cat = "*all" } } } }
    }

    @ViewBuilder private func menu(_ ch: Channel) -> some View {
        Button("Oglądaj na pełnym ekranie") { ui.playLive(ch, in: shown, full: true) }
        Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
        Button("Ukryj kanał") { store.toggleHidden(chKey, String(ch.id)) }
    }

    private func tap(_ ch: Channel) {
        if player.kind == .live && player.channel?.id == ch.id { ui.toggleFull(); return }
        ui.playLive(ch, in: shown, full: false)
    }

    // MARK: odtwarzacz i program
    private var playerColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black)
                if player.kind != .live {
                    if let c = current {
                        VStack(spacing: 14) {
                            Logo(url: c.icon, name: c.name, inset: 0.14, radius: 0).frame(width: 200, height: 112)
                            Button { ui.playLive(c, in: shown.contains(c) ? shown : (lib.chByCat[c.catId] ?? [c]), full: false) } label: { Label("Oglądaj", systemImage: "play.fill") }.buttonStyle(MButton(primary: true))
                        }
                    } else {
                        Text("Wybierz kanał z listy").font(.system(size: 14)).foregroundStyle(M.dim)
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(M.line, lineWidth: 1))
            .background(GeometryReader { g in Color.clear.preference(key: MacPreviewKey.self, value: g.frame(in: .named("root"))) })

            if let c = current {
                HStack(alignment: .top, spacing: 12) {
                    Logo(url: c.icon, name: c.name, radius: 8).frame(width: 84, height: 50)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name(c)).font(.system(size: 20, weight: .heavy)).lineLimit(1)
                        Text(nowLine).font(.system(size: 13)).foregroundStyle(M.soft).lineLimit(1)
                        if player.kind == .live {
                            Text(statusLine).font(.system(size: 12)).foregroundStyle(M.dim).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if player.kind == .live { controls(c) }
                program
            }
        }
    }

    private var nowLine: String {
        let cur = epg.first { $0.start <= Date() && $0.end > Date() } ?? epg.first
        guard let e = cur else { return "Brak informacji o programie" }
        return "\(e.title) · \(hm(e.start))–\(hm(e.end))"
    }
    private var statusLine: String {
        var p: [String] = []
        if !st.streamLabel.isEmpty { p.append(st.streamLabel) }
        p.append("zapas \(Int(st.cushion.rounded())) s")
        if !player.engineName.isEmpty { p.append(player.engineName) }
        p.append(player.alts.isEmpty ? "jedno źródło" : "źródeł zapasowych: \(player.alts.count)")
        return p.joined(separator: " · ")
    }

    private func controls(_ c: Channel) -> some View {
        HStack(spacing: 8) {
            Button { ui.toggleFull() } label: { Label("Pełny ekran", systemImage: "arrow.up.left.and.arrow.down.right") }.buttonStyle(MButton(primary: true))
            Button { player.togglePause() } label: { Label(player.paused ? "Wznów" : "Pauza", systemImage: player.paused ? "play.fill" : "pause.fill") }.buttonStyle(MButton())
            if player.timeshift { Button("Wróć do nadawania") { player.backToLive() }.buttonStyle(MButton()) }
            Button { player.switchAlt() } label: { Text(player.alts.isEmpty ? "Źródło" : "Źródło · \(player.alts.count)") }.buttonStyle(MButton()).disabled(player.alts.isEmpty)
            MacAudioMenu()
            Button { store.toggleFav("live", String(c.id)) } label: {
                Label(store.isFav("live", String(c.id)) ? "Ulubiony" : "Do ulubionych", systemImage: store.isFav("live", String(c.id)) ? "heart.fill" : "heart")
            }.buttonStyle(MButton())
            Button { player.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(MButton())
            Spacer(minLength: 0)
        }
    }

    private var program: some View {
        VStack(alignment: .leading, spacing: 9) {
            MLabel("PROGRAM")
            if epg.isEmpty { Text("Brak programu TV dla tego kanału").font(.system(size: 13)).foregroundStyle(M.dim) }
            ForEach(Array(epg.prefix(8).enumerated()), id: \.offset) { i, e in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(hm(e.start)).font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(i == 0 ? M.gold : M.dim).frame(width: 44, alignment: .leading)
                    Text(e.title).font(.system(size: 13, weight: i == 0 ? .bold : .regular)).foregroundStyle(i == 0 ? W.textPrimary : Color(hex: "#D2D2D7")).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .mCard(14)
    }

    // MARK: dane
    private func baseList() -> [Channel] {
        switch cat {
        case "*all":
            let hc = store.edit(store.editKey("live", "cats")).hidden
            return hc.isEmpty ? lib.channels : lib.channels.filter { !hc.contains($0.catId) }
        case "*fav":
            let f = store.favs[store.key("live")] ?? []
            return f.compactMap { Int($0).flatMap { lib.chById[$0] } }
        default: return lib.chByCat[cat] ?? []
        }
    }

    /// Lista liczona w tle (dziesiątki tysięcy kanałów nie mogą blokować interfejsu).
    private func rebuild() async {
        building = true
        let base = baseList()
        let e = store.edit(chKey), ord = store.edit(ordKey).order
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        let result: [Channel] = await Task.detached(priority: .userInitiated) {
            var l = base
            if !ord.isEmpty {
                let pos = Dictionary(ord.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                l = l.enumerated().sorted { a, b in
                    let pa = pos[String(a.element.id)], pb = pos[String(b.element.id)]
                    switch (pa, pb) {
                    case let (x?, y?): return x < y
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return a.offset < b.offset
                    }
                }.map { $0.element }
            }
            if !e.hidden.isEmpty { l = l.filter { !e.hidden.contains(String($0.id)) } }
            if !qq.isEmpty { l = l.filter { fold(e.names[String($0.id)] ?? $0.name).contains(qq) } }
            return l
        }.value
        if Task.isCancelled { return }
        if result != shown {
            shown = result
            rows = result.prefix(1500).enumerated().map { NumRow(id: $1.id, num: $0 + 1, ch: $1) }
            more = max(0, result.count - 1500)
        }
        building = false
    }
}

struct NumRow: Identifiable { let id: Int; let num: Int; let ch: Channel }

/// Wiersz kanału: logo, nazwa, bieżąca audycja z postępem.
struct MacChannelRow: View {
    let ch: Channel
    let name: String
    let playing: Bool
    let action: () -> Void
    @State private var now: EpgItem?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Logo(url: ch.icon, name: ch.name, radius: 7).frame(width: 64, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    if let e = now {
                        Text(e.title).font(.system(size: 12)).opacity(0.7).lineLimit(1)
                        ThinProgress(value: Date().timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)))
                    }
                }
                Spacer(minLength: 0)
                if playing { Image(systemName: "play.fill").font(.system(size: 11)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MRow(selected: playing))
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

/// Wybór ścieżki dźwięku (gdy kanał albo film ma ich kilka).
struct MacAudioMenu: View {
    @ObservedObject var p = PlayerModel.shared
    var body: some View {
        Menu {
            let tracks = p.audioTracks
            if tracks.isEmpty { Text("Jedna ścieżka dźwięku") }
            ForEach(tracks, id: \.0) { t in Button(t.1) { p.setAudio(t.0) } }
        } label: { Text("Dźwięk").font(.system(size: 13, weight: .semibold)) }
        .menuStyle(.borderlessButton).fixedSize()
        .padding(.horizontal, 12).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.row))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
    }
}

/// Stan kanału nad obrazem w podglądzie (włączanie, zacięcie, brak sygnału, komunikat) + dwuklik = pełny ekran.
struct MacPreviewOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { MacUI.shared.toggleFull() }
            MacPlayerStatus(compact: true).allowsHitTesting(false)
        }
    }
}

/// Wspólne dla podglądu i pełnego ekranu: plansza braku sygnału, logo przy starcie kanału, kółko przy zacięciu, komunikaty.
struct MacPlayerStatus: View {
    let compact: Bool
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    var body: some View {
        ZStack {
            if p.kind == .live, let why = p.noSignal {
                VStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: compact ? 24 : 34)).foregroundStyle(M.soft)
                    Text("Brak sygnału").font(.system(size: compact ? 18 : 26, weight: .heavy))
                    Text(why).font(.system(size: compact ? 12 : 15)).foregroundStyle(M.soft).multilineTextAlignment(.center).lineLimit(3)
                    Text("Ponawiam automatycznie. ↑↓ inny kanał · „Źródło” – zapasowe źródło").font(.system(size: compact ? 11 : 14)).foregroundStyle(Color(hex: "#D2D2D7"))
                }
                .padding(.horizontal, 28).padding(.vertical, 20).frame(maxWidth: 560)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.bg.opacity(0.94)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(M.line, lineWidth: 1))
            } else if p.kind == .live, p.starting, let ch = p.channel {
                VStack(spacing: 16) {
                    Logo(url: ch.icon, name: ch.name, inset: 0.1, radius: 0).frame(width: compact ? 150 : 220, height: compact ? 84 : 124).id(ch.id)
                    ProgressView()
                }
            } else if st.stalled {
                ProgressView().controlSize(.large)
            }
            if !p.notice.isEmpty {
                Text(p.notice).font(.system(size: compact ? 12 : 15, weight: .medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(M.bg.opacity(0.92)))
                    .frame(maxWidth: 760).frame(maxHeight: .infinity, alignment: .top).padding(.top, compact ? 12 : 60)
            }
        }
    }
}
