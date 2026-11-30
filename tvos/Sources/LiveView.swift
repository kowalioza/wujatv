import SwiftUI

/// Live TV: kategorie | kanały | podgląd z kartą EPG.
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
    @State private var sel: Set<String> = []

    private var chKey: String { store.editKey("live", "ch") }
    private var ordKey: String { store.editKey("live", "ord:\(cat)") }

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            CategoryColumn(sec: "live", cats: lib.liveCats, counts: lib.liveCounts, total: lib.channels.count, selected: $cat, editMode: editMode)
                .frame(width: 430)
            channelColumn.frame(width: 640)
            PreviewColumn()
        }
        .padding(.horizontal, W.marginH - 20).padding(.bottom, W.marginV)
        .editDialogs($editTarget)
        .task(id: "\(cat)|\(q)|\(editMode)|\(lib.channels.count)|\(store.editsVersion)") { await rebuild() }
        .onAppear { if let c = nav.liveCat { cat = c; nav.liveCat = nil } }
        .onChange(of: editMode) { _ in sel = [] }
        .onChange(of: cat) { _ in sel = [] }
    }

    private var channelColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionBar(placeholder: "Szukaj kanału…", query: $q, editMode: $editMode)
            if editMode {
                BulkBar(count: sel.count,
                        all: { sel = Set(shown.map { String($0.id) }) }, none: { sel = [] },
                        hide: { store.setHidden(chKey, sel, true) }, show: { store.setHidden(chKey, sel, false) },
                        top: { store.moveToTop(ordKey, all: store.apply(ordKey, baseList(), id: { String($0.id) }, showHidden: true).map { String($0.id) }, sel) })
            }
            if let e = lib.error {
                Text("Nie udało się wczytać list: \(e)").foregroundStyle(W.bad).font(.system(size: 22))
                Button("Spróbuj ponownie") { Task { await lib.load(force: true) } }.buttonStyle(PillStyle())
            }
            if rows.isEmpty {
                if lib.loading || building { ProgressView().frame(maxWidth: .infinity).padding(40) }
                else { EmptyState(icon: cat == "*fav" ? "star" : "tv", text: cat == "*fav" ? "Brak ulubionych kanałów.\nPrzytrzymaj OK na kanale i wybierz „Dodaj do ulubionych”." : "Brak kanałów") }
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        let names = store.edit(chKey)
                        ForEach(rows) { row in
                            let ch = row.ch
                            ChannelRow(ch: ch, num: row.num, name: names.names[String(ch.id)] ?? ch.name,
                                       hidden: names.hidden.contains(String(ch.id)), playing: player.channel?.id == ch.id,
                                       checked: editMode ? sel.contains(String(ch.id)) : nil) {
                                tap(ch, name: names.names[String(ch.id)] ?? ch.name, hidden: names.hidden.contains(String(ch.id)))
                            } edit: {
                                openEdit(ch, name: names.names[String(ch.id)] ?? ch.name, hidden: names.hidden.contains(String(ch.id)))
                            }
                            .id(ch.id)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    if more > 0 { Text("…i jeszcze \(more) kanałów – wybierz kategorię albo użyj wyszukiwania").font(.system(size: 20)).foregroundStyle(W.textTertiary).padding(20) }
                }
                .onAppear { if let id = player.channel?.id { sv.scrollTo(id, anchor: .center) } }
            }
        }
        .focusSection()
    }

    private func tap(_ ch: Channel, name: String, hidden: Bool) {
        if editMode { let k = String(ch.id); if sel.contains(k) { sel.remove(k) } else { sel.insert(k) }; return }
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
            let hc = store.edit(store.editKey("live", "cats")).hidden
            return hc.isEmpty ? lib.channels : lib.channels.filter { !hc.contains($0.catId) }
        case "*fav":
            let f = store.favs[store.key("live")] ?? []
            return f.compactMap { Int($0).flatMap { lib.chById[$0] } }
        default: return lib.chByCat[cat] ?? []
        }
    }

    /// Lista liczona w tle (dziesiątki tysięcy kanałów nie mogą blokować pilota).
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
            rows = result.prefix(1500).enumerated().map { NumRow(id: $1.id, num: $0 + 1, ch: $1) }
            more = max(0, result.count - 1500)
        }
        building = false
    }
}

struct NumRow: Identifiable { let id: Int; let num: Int; let ch: Channel }

struct EmptyState: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 54)).foregroundStyle(W.textTertiary)
            Text(text).font(.system(size: 24)).foregroundStyle(W.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(40)
    }
}

struct ChannelRow: View {
    let ch: Channel
    let num: Int
    let name: String
    let hidden: Bool
    let playing: Bool
    var checked: Bool? = nil
    let action: () -> Void
    let edit: () -> Void
    @EnvironmentObject var store: Store
    @State private var now: EpgItem?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    if let c = checked { Image(systemName: c ? "checkmark.circle.fill" : "circle").font(.system(size: 28)) }
                    Logo(url: ch.icon, name: ch.name).frame(width: 76, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("\(num) ·").monospacedDigit()
                            Text(name).lineLimit(1)
                        }
                        .font(.system(size: 27, weight: .bold)).opacity(hidden ? 0.45 : 1)
                        HStack {
                            Text(now?.title ?? " ").lineLimit(1)
                            Spacer(minLength: 8)
                            if let n = now { Text("\(hm(n.start))–\(hm(n.end))").monospacedDigit() }
                        }
                        .font(.system(size: 21)).foregroundStyle(.secondary)
                    }
                    if playing { Image(systemName: "play.fill").foregroundStyle(W.accentRuby) }
                    if hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
                    QualityDot(level: store.qLevel(ch.key))
                    if store.isFav("live", String(ch.id)) { Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(W.accentRuby) }
                }
                ThinProgress(value: now.map { Date().timeIntervalSince($0.start) / max(1, $0.end.timeIntervalSince($0.start)) } ?? 0).opacity(now == nil ? 0 : 1)
            }
        }
        .buttonStyle(CardStyle(selected: playing, radius: 18, padH: 18, padV: 12))
        .contextMenu {
            Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
            Button("Zmień nazwę lub przesuń…") { edit() }
        }
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

/// Prawa kolumna: podgląd 16:9 + szklana karta EPG.
struct PreviewColumn: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black)
                if p.kind != .live {
                    VStack(spacing: 14) {
                        Image(systemName: "play.tv").font(.system(size: 60)).foregroundStyle(W.textTertiary)
                        Text("Wybierz kanał z listy").foregroundStyle(W.textSecondary)
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(GeometryReader { g in Color.clear.preference(key: PreviewRectKey.self, value: g.frame(in: .named("root"))) })
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(W.glassSpecularBorder, lineWidth: 1))
            .shadow(color: W.accentRuby.opacity(p.kind == .live ? 0.12 : 0), radius: 40)
            .overlay(alignment: .topLeading) { if p.kind == .live { Badge("NA ŻYWO", fire: true).padding(16) } }
            .overlay(alignment: .bottomTrailing) { if p.kind == .live, !st.streamLabel.isEmpty { Badge(st.streamLabel).padding(16) } }
            .overlay { if st.stalled && p.kind == .live { ProgressView() } }

            if p.kind == .live, let ch = p.channel {
                VStack(alignment: .leading, spacing: 16) {
                    Text(p.epg.first?.title ?? ch.name).font(.system(size: 38, weight: .bold)).lineLimit(2)
                    if p.epg.first != nil { Text(ch.name).font(.system(size: 24)).foregroundStyle(W.textSecondary).lineLimit(1) }
                    HStack(spacing: 18) {
                        Button { p.fullscreen = true } label: { Label("Pełny ekran", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                        Button { store.toggleFav("live", String(ch.id)) } label: {
                            Label("Ulubione", systemImage: store.isFav("live", String(ch.id)) ? "heart.fill" : "heart")
                        }.buttonStyle(PillStyle())
                        if !p.alts.isEmpty {
                            Button { p.switchAlt() } label: { Image(systemName: "arrow.left.arrow.right") }.buttonStyle(CircleStyle(size: 64))
                        }
                    }
                    if p.epg.count > 1 {
                        Text("Następnie").font(.system(size: 24, weight: .semibold)).foregroundStyle(W.textSecondary).padding(.top, 6)
                        ForEach(Array(p.epg.dropFirst().prefix(4).enumerated()), id: \.offset) { _, e in
                            HStack(alignment: .firstTextBaseline, spacing: 20) {
                                Text(hm(e.start)).monospacedDigit().foregroundStyle(W.textSecondary).frame(width: 90, alignment: .leading)
                                Text(e.title).lineLimit(1)
                            }
                            .font(.system(size: 24))
                        }
                    } else if p.epg.isEmpty {
                        Text("Brak programu TV dla tego kanału").font(.system(size: 22)).foregroundStyle(W.textTertiary)
                    }
                }
                .padding(30)
                .frame(maxWidth: .infinity, alignment: .leading)
                .wujaGlass(cornerRadius: 24)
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
