import SwiftUI

/// Live TV: kategorie | kanały | podgląd z EPG – jak w wersji Windows.
struct LiveView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var player = PlayerModel.shared
    @ObservedObject var nav = Nav.shared
    @State private var cat = "*all"
    @State private var q = ""
    @State private var editMode = false
    @State private var shown: [Channel] = []
    @State private var rows: [NumRow] = []
    @State private var more = 0
    @State private var editTarget: EditTarget?
    @State private var building = false

    private var chKey: String { store.editKey("live", "ch") }
    private var ordKey: String { store.editKey("live", "ord:\(cat)") }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            TopBar(placeholder: "Szukaj kanału…", query: $q, editMode: $editMode)
            HStack(alignment: .top, spacing: 30) {
                CategoryColumn(sec: "live", cats: lib.liveCats, counts: lib.liveCounts, total: lib.channels.count, selected: $cat, editMode: editMode)
                    .frame(width: 400)
                channelColumn.frame(width: 640)
                PreviewColumn()
            }
        }
        .editDialogs($editTarget)
        .task(id: "\(cat)|\(q)|\(editMode)|\(lib.channels.count)|\(store.editsVersion)") { await rebuild() }
        .onAppear { if let c = nav.liveCat { cat = c; nav.liveCat = nil } }
    }

    private var channelColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let e = lib.error {
                Text("Nie udało się wczytać list: \(e)").foregroundStyle(T.bad).font(.system(size: 22))
                Button("Spróbuj ponownie") { Task { await lib.load(force: true) } }.buttonStyle(PillStyle())
            }
            if rows.isEmpty && !lib.loading && !building {
                Text(cat == "*fav" ? "Brak ulubionych – przytrzymaj przycisk na kanale i wybierz „Dodaj do ulubionych”." : "Brak kanałów").foregroundStyle(T.text2).padding(20)
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        let names = store.edit(chKey)
                        ForEach(rows) { row in
                            let ch = row.ch
                            ChannelRow(ch: ch, num: row.num, name: names.names[String(ch.id)] ?? ch.name,
                                       hidden: names.hidden.contains(String(ch.id)), playing: player.channel?.id == ch.id) {
                                tap(ch, name: names.names[String(ch.id)] ?? ch.name, hidden: names.hidden.contains(String(ch.id)))
                            } edit: {
                                openEdit(ch, name: names.names[String(ch.id)] ?? ch.name, hidden: names.hidden.contains(String(ch.id)))
                            }
                            .id(ch.id)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    if more > 0 { Text("…i jeszcze \(more) kanałów – wybierz kategorię albo użyj wyszukiwania").font(.system(size: 20)).foregroundStyle(T.muted).padding(20) }
                }
                .onAppear { if let id = player.channel?.id { sv.scrollTo(id, anchor: .center) } }
            }
        }
        .focusSection()
    }

    private func tap(_ ch: Channel, name: String, hidden: Bool) {
        if editMode { openEdit(ch, name: name, hidden: hidden); return }
        if player.channel?.id == ch.id && player.kind == .live { player.fullscreen = true; return }
        player.playLive(ch, in: shown)
    }

    private func openEdit(_ ch: Channel, name: String, hidden: Bool) {
        let ids = store.apply(ordKey, baseList(), id: { String($0.id) }, showHidden: true).map { String($0.id) }
        editTarget = EditTarget(key: chKey, orderKey: ordKey, itemId: String(ch.id), name: name, ids: ids, hidden: hidden)
    }

    private func baseList() -> [Channel] {
        switch cat {
        case "*all":
            // „Wszystkie” – bez kanałów z ukrytych kategorii
            let hc = store.edit(store.editKey("live", "cats")).hidden
            return hc.isEmpty ? lib.channels : lib.channels.filter { !hc.contains($0.catId) }
        case "*fav":
            let f = store.favs[store.key("live")] ?? []
            return f.compactMap { Int($0).flatMap { lib.chById[$0] } }
        default: return lib.chByCat[cat] ?? []
        }
    }

    /// Lista liczona w tle (57 tys. kanałów nie może blokować pilota).
    private func rebuild() async {
        building = true
        let base = baseList()
        let e = store.edit(chKey), ord = store.edit(ordKey).order
        let qq = fold(q.trimmingCharacters(in: .whitespaces))
        let em = editMode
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
            if !em && !e.hidden.isEmpty { l = l.filter { !e.hidden.contains(String($0.id)) } }
            if !qq.isEmpty { l = l.filter { fold(e.names[String($0.id)] ?? $0.name).contains(qq) } }
            return l
        }.value
        if Task.isCancelled { return }
        if result != shown {
            shown = result
            // lista na ekranie: najwyżej 1500 pozycji (pełna lista zostaje do przełączania kanałów i wyszukiwania)
            rows = result.prefix(1500).enumerated().map { NumRow(id: $1.id, num: $0 + 1, ch: $1) }
            more = max(0, result.count - 1500)
        }
        building = false
    }
}

struct NumRow: Identifiable { let id: Int; let num: Int; let ch: Channel }

struct ChannelRow: View {
    let ch: Channel
    let num: Int
    let name: String
    let hidden: Bool
    let playing: Bool
    let action: () -> Void
    let edit: () -> Void
    @EnvironmentObject var store: Store
    @State private var now: EpgItem?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 18) {
                Text("\(num)").font(.system(size: 22, weight: .semibold)).foregroundStyle(T.muted).monospacedDigit().frame(width: 56, alignment: .trailing)
                Logo(url: ch.icon, name: name).frame(width: 84, height: 58)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if hidden { Image(systemName: "eye.slash").foregroundStyle(T.muted) }
                        Text(name).font(.system(size: 25, weight: .bold)).lineLimit(1).foregroundStyle(hidden ? T.muted : T.text)
                    }
                    if let n = now {
                        Text(n.title).font(.system(size: 19)).foregroundStyle(T.text2).lineLimit(1)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule().fill(T.fireH).frame(width: g.size.width * progress(n))
                            }
                        }.frame(height: 4)
                    }
                }
                Spacer(minLength: 6)
                if playing { Image(systemName: "play.fill").foregroundStyle(T.fireEnd) }
                QualityDot(level: store.qLevel(ch.key))
                if store.isFav("live", String(ch.id)) { Text("♥").foregroundStyle(T.fireEnd) }
            }
        }
        .buttonStyle(CardStyle(selected: playing, radius: 14, padH: 14, padV: 10, fireWhenSelected: false))
        .contextMenu {
            Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
            Button("Edytuj (ukryj, nazwa, kolejność)…") { edit() }
        }
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }

    private func progress(_ e: EpgItem) -> CGFloat {
        CGFloat(max(0, min(1, Date().timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)))))
    }
}

/// Prawa kolumna Live TV: podgląd obrazu + program (EPG) + przyciski.
struct PreviewColumn: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color.black)
                if p.kind != .live {
                    VStack(spacing: 14) {
                        Image(systemName: "tv").font(.system(size: 60)).foregroundStyle(T.muted)
                        Text("Wybierz kanał z listy").foregroundStyle(T.text2)
                        Text("Drugie kliknięcie na kanale – pełny ekran").font(.system(size: 19)).foregroundStyle(T.muted)
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(GeometryReader { g in Color.clear.preference(key: PreviewRectKey.self, value: g.frame(in: .named("root"))) })
            .overlay(alignment: .topLeading) {
                if p.kind == .live {
                    HStack(spacing: 8) {
                        Badge("NA ŻYWO", fire: true)
                        if st.videoSize.height > 0 { Badge(resLabel(st.videoSize)) }
                        if st.stalled { Badge("buforowanie…") }
                    }.padding(14)
                }
            }
            if p.kind == .live, let ch = p.channel {
                Text(ch.name).font(.system(size: 30, weight: .heavy)).lineLimit(1)
                HStack(spacing: 18) {
                    Button("⛶ Pełny ekran") { p.fullscreen = true }.buttonStyle(PillStyle(primary: true))
                    Button(store.isFav("live", String(ch.id)) ? "♥ W ulubionych" : "♡ Ulubione") { store.toggleFav("live", String(ch.id)) }.buttonStyle(PillStyle())
                    if !p.alts.isEmpty { Button("⇄ Źródło (\(p.alts.count))") { p.switchAlt() }.buttonStyle(PillStyle()) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(p.epg.enumerated()), id: \.offset) { i, e in
                            HStack(alignment: .top, spacing: 16) {
                                Text(hm(e.start)).font(.system(size: 20, weight: .bold)).monospacedDigit().foregroundStyle(i == 0 ? T.fireEnd : T.text2).frame(width: 80, alignment: .leading)
                                Text(e.title).font(.system(size: 21, weight: i == 0 ? .bold : .regular)).lineLimit(2)
                            }
                        }
                        if p.epg.isEmpty { Text("Brak programu (EPG) dla tego kanału").foregroundStyle(T.muted).font(.system(size: 20)) }
                    }
                    .padding(16)
                }
                .background(T.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }
}

func hm(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
func resLabel(_ s: CGSize) -> String {
    let h = Int(s.height)
    return h >= 2000 ? "4K" : h >= 1000 ? "1080p" : h >= 700 ? "720p" : "\(h)p"
}
