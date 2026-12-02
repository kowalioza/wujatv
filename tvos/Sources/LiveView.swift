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
    @State private var focusCh: Channel?
    private var lastWatched: Channel? { store.lastChannel[store.currentId ?? "-"].flatMap { lib.chById[$0] } }
    private var catTitle: String {
        switch cat {
        case "*all": return "Wszystkie kanały"
        case "*fav": return "Ulubione"
        default: return lib.liveCats.first { $0.id == cat }.map { store.name(store.editKey("live", "cats"), $0.id, $0.name) } ?? "Kanały"
        }
    }

    private var chKey: String { store.editKey("live", "ch") }
    private var ordKey: String { store.editKey("live", "ord:\(cat)") }

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 6) {
                Text("KATEGORIE").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(Color(hex: "#9A9AA1")).padding(.horizontal, 30).padding(.top, 20)
                CategoryColumn(sec: "live", cats: lib.liveCats, counts: lib.liveCounts, total: lib.channels.count, selected: $cat, editMode: editMode)
            }
            .frame(width: 410)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(hex: "#131318")))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(hex: "#2E2E36"), lineWidth: 1))
            channelColumn.frame(width: 690)
            PreviewColumn(ch: focusCh ?? lastWatched, name: { c in store.edit(chKey).names[String(c.id)] ?? c.name }) { c in player.playLive(c, in: shown.contains(c) ? shown : (lib.chByCat[c.catId] ?? [c])) }
        }
        .padding(.horizontal, W.marginH - 20).padding(.bottom, 16)
        .task(id: focusCh?.id) {
            // klatka dopiero, gdy fokus chwilę postoi na kanale – przewijanie listy nie łączy się z dostawcą
            guard let c = focusCh else { return }
            // Konto z limitem 1 połączenia: klatka zajmuje to jedyne połączenie, więc OK wciśnięte zaraz po niej czekało,
            // aż dostawca je zwolni. Tam klatkę pobieramy dopiero po dłuższym postoju fokusu i bez sąsiednich kanałów.
            let single = ConnGate.shared.limit(store.currentId ?? "-") <= 1
            try? await Task.sleep(nanoseconds: single ? 900_000_000 : 200_000_000)
            if Task.isCancelled { return }
            // zawczasu także sąsiednie kanały – przejście o wiersz pokazuje klatkę od razu
            var more: [Channel] = []
            if !single, let i = shown.firstIndex(of: c) { more = [i + 1, i - 1].filter { $0 >= 0 && $0 < shown.count }.map { shown[$0] } }
            LiveThumbs.shared.request(c, more: more)
        }
        .editDialogs($editTarget)
        .task(id: "\(cat)|\(q)|\(editMode)|\(lib.channels.count)|\(store.editsVersion)") { await rebuild() }
        .onAppear { if let c = nav.liveCat { cat = c; nav.liveCat = nil } }
        .onChange(of: editMode) { _ in sel = [] }
        .onChange(of: cat) { _ in sel = [] }
    }

    private var channelColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("KATEGORIA · KANAŁÓW: \(shown.count)").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(W.accentRuby)
                Text(catTitle).font(.system(size: 34, weight: .heavy)).lineLimit(1)
            }
            .padding(.horizontal, 16)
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
                    LazyVStack(spacing: 8) {
                        let names = store.edit(chKey)
                        ForEach(rows) { row in
                            let ch = row.ch
                            ChannelRow(ch: ch, num: row.num, name: names.names[String(ch.id)] ?? ch.name,
                                       hidden: names.hidden.contains(String(ch.id)), playing: player.channel?.id == ch.id, onFocus: { focusCh = ch },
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
                .onAppear { if let id = player.channel?.id ?? lastWatched?.id { sv.scrollTo(id, anchor: .center) } }
            }
            HStack(spacing: 28) { osdHint("▲▼", "kanał"); osdHint("◀▶", "kategorie / podgląd"); osdHint("OK", "oglądaj"); osdHint("Przytrzymaj OK", "ulubione, edycja") }
                .padding(.horizontal, 16)
        }
        .focusSection()
    }

    private func tap(_ ch: Channel, name: String, hidden: Bool) {
        if editMode { let k = String(ch.id); if sel.contains(k) { sel.remove(k) } else { sel.insert(k) }; return }
        player.playLive(ch, in: shown)   // OK od razu włącza kanał na pełnym ekranie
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

func osdHint(_ k: String, _ t: String) -> some View {
    (Text(k).foregroundColor(W.accentRuby).fontWeight(.bold) + Text("  " + t).foregroundColor(Color(hex: "#D2D2D7"))).font(.system(size: 21))
}

struct ChannelRow: View {
    let ch: Channel
    let num: Int
    let name: String
    let hidden: Bool
    let playing: Bool
    var onFocus: () -> Void = {}
    var checked: Bool? = nil
    let action: () -> Void
    let edit: () -> Void
    @EnvironmentObject var store: Store
    @State private var now: EpgItem?
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 18) {
                if let c = checked { Image(systemName: c ? "checkmark.circle.fill" : "circle").font(.system(size: 28)) }
                Logo(url: ch.icon, name: ch.name).frame(width: 116, height: 66)
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.system(size: 27, weight: .bold)).lineLimit(1).opacity(hidden ? 0.45 : 1)
                    Text(now?.title ?? " ").font(.system(size: 20)).foregroundStyle(.secondary).lineLimit(1)
                    ThinProgress(value: now.map { Date().timeIntervalSince($0.start) / max(1, $0.end.timeIntervalSince($0.start)) } ?? 0).frame(height: 5).opacity(now == nil ? 0 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
                QualityDot(level: store.qLevel(ch.key))
                if store.isFav("live", String(ch.id)) { Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(W.accentRuby) }
                if let n = now { Text(hm(n.end)).font(.system(size: 22)).monospacedDigit().foregroundStyle(.secondary) }
            }
        }
        .buttonStyle(CardStyle(selected: playing, radius: 16, padH: 18, padV: 12, scale: 1.0))
        .focused($focused)
        .onChange(of: focused) { f in if f { onFocus() } }
        .contextMenu {
            Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
            Button("Zmień nazwę lub przesuń…") { edit() }
        }
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

/// Prawa kolumna: klatka z zaznaczonego kanału, karta „teraz / potem” jak w pasku kanału, program.
struct PreviewColumn: View {
    let ch: Channel?
    let name: (Channel) -> String
    let play: (Channel) -> Void
    @ObservedObject var thumbs = LiveThumbs.shared
    @EnvironmentObject var store: Store
    @State private var epg: [EpgItem] = []
    private let panelBg = Color(hex: "#0C0C10")
    private let panel2 = Color(hex: "#131318")
    private let line = Color(hex: "#2E2E36")
    private let soft = Color(hex: "#B4B4BA")

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black)
                if let c = ch, let img = thumbs.images[c.id] {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                } else if let c = ch {
                    Logo(url: c.icon, name: c.name, inset: 0.2, radius: 0).frame(width: 300, height: 170).opacity(0.9)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "play.tv").font(.system(size: 60)).foregroundStyle(W.textTertiary)
                        Text("Wybierz kanał z listy").foregroundStyle(W.textSecondary)
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(line, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if let c = ch, thumbs.images[c.id] != nil {
                    Text("KLATKA Z KANAŁU").font(.system(size: 18, weight: .bold)).tracking(1.5).foregroundStyle(soft)
                        .padding(.horizontal, 14).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(panelBg)).padding(16)
                }
            }


            if let c = ch {
                let cur = epg.first { $0.start <= Date() && $0.end > Date() } ?? epg.first
                let rest = epg.filter { e in cur.map { e.start >= $0.end } ?? false }
                HStack(spacing: 0) {
                    Logo(url: c.icon, name: c.name, inset: 0.14, radius: 0).frame(width: 150)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(name(c)).font(.system(size: 20, weight: .bold)).foregroundStyle(soft).lineLimit(1)
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("TERAZ").font(.system(size: 19, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby)
                            Text(cur?.title ?? "Brak informacji o programie").font(.system(size: 28, weight: .bold)).lineLimit(1)
                        }
                        if let e = cur {
                            HStack(spacing: 14) {
                                Text(hm(e.start)).font(.system(size: 21)).monospacedDigit().foregroundStyle(soft)
                                ThinProgress(value: Date().timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))).frame(height: 7)
                                Text(hm(e.end)).font(.system(size: 21)).monospacedDigit().foregroundStyle(soft)
                            }
                        }
                        if let n = rest.first {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text("POTEM").font(.system(size: 19, weight: .bold)).tracking(1.5).foregroundStyle(Color(hex: "#9A9AA1"))
                                Text("\(hm(n.start)) · \(n.title)").font(.system(size: 22)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .frame(height: 190)
                .background(panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(line, lineWidth: 1))

                HStack(spacing: 14) {
                    Button { play(c) } label: { Label("Oglądaj", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                    Button { store.toggleFav("live", String(c.id)) } label: {
                        Label("Ulubione", systemImage: store.isFav("live", String(c.id)) ? "heart.fill" : "heart")
                    }.buttonStyle(PillStyle())
                }
                if rest.count > 1 {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PROGRAM KANAŁU").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(Color(hex: "#9A9AA1"))
                        ForEach(Array(rest.dropFirst().prefix(3).enumerated()), id: \.offset) { _, e in
                            HStack(alignment: .firstTextBaseline, spacing: 18) {
                                Text(hm(e.start)).monospacedDigit().foregroundStyle(soft).frame(width: 80, alignment: .leading)
                                Text(e.title).lineLimit(1)
                            }
                            .font(.system(size: 22))
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(panel2))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(line, lineWidth: 1))
                }
            }
            Spacer(minLength: 0)
        }
        .focusSection()
        .task(id: ch?.id) {
            epg = []
            guard let c = ch else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let e = await GuideEpg.shared.get(c)
            if !Task.isCancelled { epg = e.filter { $0.end > Date() } }
        }
    }
}

func hm(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
func resLabel(_ s: CGSize) -> String {
    let h = Int(s.height)
    return h >= 2000 ? "4K" : h >= 1000 ? "1080p" : h >= 700 ? "720p" : "\(h)p"
}
