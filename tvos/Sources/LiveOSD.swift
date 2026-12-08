import SwiftUI

/// Program kilku kanałów dla przewodnika (pamięć 10 min, najwyżej 3 zapytania naraz).
actor GuideEpg {
    static let shared = GuideEpg()

    /// Porządkuje program od dostawcy: te same audycje podane dwa razy i audycje nachodzące na siebie
    /// zamienia na jedną oś czasu (audycja kończy się tam, gdzie zaczyna się następna).
    static func tidy(_ items: [EpgItem]) -> [EpgItem] {
        var out: [EpgItem] = []
        for e in items.sorted(by: { $0.start < $1.start }) where e.end > e.start {
            guard let last = out.last else { out.append(e); continue }
            if e.start >= last.end { out.append(e); continue }
            // zaczyna się prawie razem z poprzednią – to ta sama pozycja podana drugi raz
            if e.start.timeIntervalSince(last.start) < 300 { continue }
            out[out.count - 1] = EpgItem(title: last.title, start: last.start, end: e.start)
            out.append(e)
        }
        return out
    }
    private var cache: [String: (at: Date, items: [EpgItem])] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func get(_ ch: Channel) async -> [EpgItem] {
        let key = "\(Store.shared.currentId ?? "-"):\(ch.id)"   // numery kanałów na różnych kontach się powtarzają
        if let c = cache[key], Date().timeIntervalSince(c.at) < 600 { return c.items }
        while running >= 3 { await withCheckedContinuation { waiters.append($0) } }
        running += 1
        let e = GuideEpg.tidy(await EpgService.epg(for: ch, limit: 16, allowDownload: true))
        running -= 1
        if !waiters.isEmpty { waiters.removeFirst().resume() }
        cache[key] = (Date(), e)
        if cache.count > 600 { cache.removeAll() }
        return e
    }
}

/// Odtwarzacz Live TV w stylu dekodera. Obraz gra cały czas, a pilot działa bez wchodzenia w menu:
/// ▲▼ – kanał w górę / w dół (z paskiem kanału), OK – lista kanałów, ◀ – przewodnik, ▶ – opcje kanału,
/// Wstecz – zamyka panel, a bez panelu wraca do aplikacji.
struct LiveOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @ObservedObject var lib = Library.shared
    @EnvironmentObject var store: Store
    enum Panel { case none, banner, list, guide, options }
    enum F: Hashable { case catcher, ch(Int), g(Int), opt(Int) }
    @State private var panel: Panel = .banner
    @State private var touched = Date()
    @State private var audio = false
    @State private var subs = false
    @State private var epgSheet = false
    @State private var listCat = ""
    @State private var listRows: [Channel] = []
    @State private var guideStart = Date()
    @State private var guideFocus: Channel?
    @State private var guideEpg: [Int: [EpgItem]] = [:]
    @FocusState private var focus: F?

    private let panelBg = Color(hex: "#0C0C10")
    private let line = Color(hex: "#2E2E36")
    private let soft = Color(hex: "#B4B4BA")
    private var isPanel: Bool { panel == .list || panel == .guide || panel == .options }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // pierwsze OK pokazuje pasek kanału, drugie (gdy pasek widać) – listę kanałów
                Button {
                    touched = Date()
                    if EventsModel.shared.due != nil { EventsModel.shared.switchToDue() }
                    else if panel == .none { withAnimation(.easeOut(duration: 0.2)) { panel = .banner } }
                    else { openList() }
                } label: {
                    Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(InvisibleButtonStyle())
                .focused($focus, equals: .catcher)
                .disabled(isPanel)
                .onMoveCommand { d in
                    touched = Date()
                    switch d {
                    case .up: p.zap(1); panel = .banner
                    case .down: p.zap(-1); panel = .banner
                    case .left: openGuide(geo.size)
                    case .right: openOptions()
                    default: break
                    }
                }

                if let why = p.noSignal { noSignalCard(why) }
                else if p.starting, let ch = p.channel {
                    // kanał się włącza: logo i kółko zamiast pustego czarnego ekranu
                    VStack(spacing: 26) {
                        Logo(url: ch.icon, name: ch.name, inset: 0.1, radius: 0).frame(width: 300, height: 170).id(ch.id)
                        ProgressView().scaleEffect(1.4)
                    }
                    .allowsHitTesting(false)
                }
                else if st.stalled { ProgressView().scaleEffect(1.6) }
                if !p.notice.isEmpty {
                    Text(p.notice).font(.system(size: 24, weight: .medium)).multilineTextAlignment(.center)
                        .padding(.horizontal, 30).padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(panelBg.opacity(0.92)))
                        .frame(maxWidth: 1300).frame(maxHeight: .infinity, alignment: .top).padding(.top, 120)
                }
                switch panel {
                case .none: EmptyView()
                case .banner: banner.transition(.opacity)
                case .list: listPanel.transition(.move(edge: .leading))
                case .guide: guide(geo.size).transition(.opacity)
                case .options: optionsPanel.transition(.move(edge: .trailing))
                }
            }
        }
        .onPlayPauseCommand { p.togglePause(); touched = Date(); if panel == .none { panel = .banner } }
        .onExitCommand {
            if isPanel { closePanel() } else { p.stop() }
        }
        .onAppear { focus = .catcher; touched = Date() }
        .onDisappear { p.miniRect = nil }
        .onChange(of: p.channel?.id) { _ in touched = Date(); if panel == .none { withAnimation(.easeOut(duration: 0.2)) { panel = .banner } } }
        .onChange(of: focus) { _ in touched = Date() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let idle = Date().timeIntervalSince(touched)
                if panel == .banner, idle > 5, !p.paused { withAnimation(.easeOut(duration: 0.3)) { panel = .none } }
                else if isPanel, idle > 60, !audio, !subs, !epgSheet { closePanel(); panel = .none }
            }
        }
        .confirmationDialog("Ścieżka dźwięku", isPresented: $audio) {
            ForEach(p.audioTracks, id: \.0) { t in Button(t.1) { p.setAudio(t.0) } }
            if p.audioTracks.isEmpty { Button("Ten kanał ma jedną ścieżkę dźwięku") {} }
            Button("Anuluj", role: .cancel) {}
        }
        .confirmationDialog("Napisy", isPresented: $subs) {
            ForEach(p.subTracks, id: \.0) { t in Button(t.1) { p.setSub(t.0) } }
            if p.subTracks.isEmpty { Button("Brak napisów w tym strumieniu") {} }
            Button("Anuluj", role: .cancel) {}
        }
        .sheet(isPresented: $epgSheet) { epgList }
    }

    private func closePanel() {
        p.miniRect = nil
        withAnimation(.easeOut(duration: 0.2)) { panel = .banner }
        touched = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focus = .catcher }
    }

    /// Kanał nie odpowiada: stała plansza (zamiast czarnego ekranu) – aplikacja ponawia sama, a pilot działa jak zwykle.
    private func noSignalCard(_ why: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 54)).foregroundStyle(soft)
            Text("Brak sygnału").font(.system(size: 40, weight: .heavy))
            Text(why).font(.system(size: 24)).foregroundStyle(soft).multilineTextAlignment(.center).lineLimit(3)
            Text("Ponawiam automatycznie. ▲▼ inny kanał · ▶ opcje (zapasowe źródło)").font(.system(size: 22)).foregroundStyle(Color(hex: "#D2D2D7"))
        }
        .padding(.horizontal, 48).padding(.vertical, 34).frame(maxWidth: 900)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(panelBg.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(line, lineWidth: 1))
        .allowsHitTesting(false)
    }

    // MARK: pasek kanału
    private func hint(_ k: String, _ t: String) -> some View {
        (Text(k).foregroundColor(W.accentRuby).fontWeight(.bold) + Text("  " + t).foregroundColor(Color(hex: "#D2D2D7"))).font(.system(size: 21))
    }
    private func tag(_ t: String) -> some View {
        Text(t).font(.system(size: 20, weight: .bold)).foregroundStyle(Color(hex: "#D2D2D7"))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(soft, lineWidth: 2))
    }
    private func neighbour(_ d: Int) -> Channel? {
        guard p.list.count > 1, let i = p.listIndex else { return nil }
        return p.list[(i + d + p.list.count) % p.list.count]
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 12) {
                    Circle().fill(W.live).frame(width: 12, height: 12)
                    Text(p.paused ? "PAUZA" : "NA ŻYWO").font(.system(size: 24, weight: .bold))
                    Text("opóźnienie ok. \(Int(st.cushion.rounded())) s").font(.system(size: 24)).foregroundStyle(soft)
                }
                .padding(.horizontal, 20).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg))
                Spacer()
                TimelineView(.periodic(from: .now, by: 20)) { c in Text(hm(c.date)).font(.system(size: 30, weight: .bold)).monospacedDigit() }
                    .padding(.horizontal, 22).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg))
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                ForEach([1, -1], id: \.self) { d in
                    if let n = neighbour(d) {
                        HStack(spacing: 14) {
                            Text(d > 0 ? "▲" : "▼").font(.system(size: 20, weight: .bold)).foregroundStyle(W.accentRuby)
                            Logo(url: n.icon, name: n.name, radius: 6).frame(width: 66, height: 40)
                            Text(n.name).font(.system(size: 24, weight: .semibold)).foregroundStyle(soft).lineLimit(1)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .frame(width: 560, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg.opacity(0.88)))
                    }
                }
            }
            HStack(spacing: 0) {
                // w miejscu numeru: logo stacji dopasowane do całego pola
                if let ch = p.zapPreview ?? p.channel { Logo(url: ch.icon, name: ch.name, inset: 0.14, radius: 0).frame(width: 250).id(ch.id) }
                VStack(alignment: .leading, spacing: 8) {
                    Text((p.zapPreview ?? p.channel)?.name ?? p.title).font(.system(size: 28, weight: .bold)).lineLimit(2)
                    if !st.streamLabel.isEmpty { Text(st.streamLabel).font(.system(size: 20)).foregroundStyle(soft).lineLimit(1) }
                }
                .padding(.horizontal, 26).frame(width: 330, alignment: .leading).frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text("TERAZ").font(.system(size: 21, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby)
                        Text(p.zapPreview != nil ? (p.zapEpg?.title ?? "Przełączam…") : (p.epg.first?.title ?? (p.epgLoaded ? "Brak informacji o programie" : "Wczytuję program…"))).font(.system(size: 38, weight: .bold)).lineLimit(1)
                    }
                    if p.zapPreview == nil, let e = p.epg.first {
                        HStack(spacing: 16) {
                            Text(hm(e.start)).font(.system(size: 24)).monospacedDigit().foregroundStyle(soft)
                            TimelineView(.periodic(from: .now, by: 15)) { c in
                                ThinProgress(value: c.date.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))).frame(height: 8)
                            }
                            Text(hm(e.end)).font(.system(size: 24)).monospacedDigit().foregroundStyle(soft)
                        }
                    }
                    if p.zapPreview == nil, p.epg.count > 1 {
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text("POTEM").font(.system(size: 21, weight: .bold)).tracking(1.5).foregroundStyle(Color(hex: "#9A9AA1"))
                            Text("\(hm(p.epg[1].start)) · \(p.epg[1].title)").font(.system(size: 27)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        if st.videoSize.height > 0 { tag(resLabel(st.videoSize)) }
                        if !st.codec.isEmpty { tag(String(st.codec.prefix(5))) }
                    }
                    Text(p.alts.isEmpty ? "Jedno źródło" : "Źródła zapasowe: \(p.alts.count)").font(.system(size: 21)).foregroundStyle(soft)
                }
                .padding(.horizontal, 26).frame(width: 300, alignment: .leading).frame(maxHeight: .infinity)
                .overlay(alignment: .leading) { Rectangle().fill(line).frame(width: 1) }
            }
            .frame(height: 196)
            .background(panelBg)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(line, lineWidth: 1))
            HStack(spacing: 32) {
                hint("▲▼", "kanał w górę / w dół"); hint("OK", "lista kanałów"); hint("◀", "przewodnik"); hint("▶", "opcje kanału"); hint("Wstecz", "lista Live TV")
            }
            .shadow(color: .black, radius: 4)
        }
        .padding(.horizontal, 64).padding(.top, 48).padding(.bottom, 34)
        .allowsHitTesting(false)
    }

    // MARK: lista kanałów
    private var cats: [Category] { store.apply(store.editKey("live", "cats"), lib.liveCats, id: { $0.id }, showHidden: false) }
    private func rows(for cat: String) -> [Channel] {
        let hidden = store.edit(store.editKey("live", "ch")).hidden
        let l = store.apply(store.editKey("live", "ord:\(cat)"), lib.chByCat[cat] ?? [], id: { String($0.id) }, showHidden: true)
        return hidden.isEmpty ? l : l.filter { !hidden.contains(String($0.id)) }
    }
    private func window(_ l: [Channel]) -> [Channel] {
        guard l.count > 400 else { return l }
        let i = p.channel.flatMap { c in l.firstIndex(of: c) } ?? 0
        let lo = max(0, i - 150)
        return Array(l[lo..<min(l.count, lo + 300)])
    }
    private func openList() {
        listRows = window(p.list)
        listCat = (p.channel.map { $0.catId }).flatMap { c in (lib.chByCat[c]?.count == p.list.count) ? c : nil } ?? ""
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .list }
        let id = p.channel?.id ?? listRows.first?.id ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .ch(id) }
    }
    private func switchCat(_ d: Int) {
        let cs = cats
        guard !cs.isEmpty else { return }
        let i = cs.firstIndex { $0.id == listCat } ?? (d > 0 ? -1 : 0)
        let n = cs[(i + d + cs.count) % cs.count]
        listCat = n.id
        listRows = window(rows(for: n.id))
        touched = Date()
        if let f = listRows.first?.id { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus = .ch(f) } }
    }
    private var catTitle: String {
        if let c = lib.liveCats.first(where: { $0.id == listCat }) { return store.name(store.editKey("live", "cats"), c.id, c.name) }
        return "Bieżąca lista"
    }

    private var listPanel: some View {
        HStack(spacing: 0) {
            VStack(spacing: 16) {
                HStack {
                    Text("◀").font(.system(size: 30, weight: .heavy)).foregroundStyle(W.accentRuby)
                    VStack(spacing: 2) {
                        Text("KATEGORIA").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(Color(hex: "#9A9AA1"))
                        Text(catTitle).font(.system(size: 36, weight: .heavy)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    Text("▶").font(.system(size: 30, weight: .heavy)).foregroundStyle(W.accentRuby)
                }
                ScrollViewReader { sv in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(listRows) { ch in
                                Button {
                                    if ch.id != p.channel?.id { p.playLive(ch, in: listCat.isEmpty ? p.list : rows(for: listCat)) }
                                    closePanel()
                                } label: {
                                    HStack(spacing: 18) {
                                        Logo(url: ch.icon, name: ch.name).frame(width: 124, height: 72)
                                        OsdRow(ch: ch)
                                        if ch.id == p.channel?.id { Image(systemName: "play.fill").font(.system(size: 20)) }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(CardStyle(selected: ch.id == p.channel?.id, radius: 16, padH: 18, padV: 12, scale: 1.0))
                                .focused($focus, equals: .ch(ch.id))
                                .onMoveCommand { d in if d == .left { switchCat(-1) } else if d == .right { switchCat(1) } }
                                .id(ch.id)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
                }
                HStack(spacing: 26) { hint("▲▼", "kanał"); hint("◀▶", "kategoria"); hint("OK", "włącz"); hint("Wstecz", "zamknij") }
            }
            .padding(.leading, 64).padding(.trailing, 36).padding(.top, 44).padding(.bottom, 28)
            .frame(width: 860)
            .background(panelBg)
            .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
            .focusSection()
            Spacer()
        }
    }

    // MARK: przewodnik
    private func openGuide(_ size: CGSize) {
        listRows = window(p.list)
        let t = Date().timeIntervalSince1970
        guideStart = Date(timeIntervalSince1970: (t / 1800).rounded(.down) * 1800)
        guideFocus = p.channel
        touched = Date()
        p.miniRect = CGRect(x: 64, y: 44, width: 516, height: 290)
        withAnimation(.easeOut(duration: 0.2)) { panel = .guide }
        let id = p.channel?.id ?? listRows.first?.id ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .g(id) }
    }
    private let guideSpan: Double = 7200

    private func guide(_ size: CGSize) -> some View {
        let hole = CGRect(x: 64, y: 44, width: 516, height: 290)
        let fc = guideFocus ?? p.channel
        let items = fc.flatMap { guideEpg[$0.id] } ?? []
        let cur = items.first { $0.start <= Date() && $0.end > Date() } ?? items.first
        return ZStack(alignment: .topLeading) {
            // tło z „oknem” na obraz kanału
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRoundedRect(in: hole, cornerSize: CGSize(width: 18, height: 18))
            }
            .fill(panelBg, style: FillStyle(eoFill: true))
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 32) {
                    Color.clear.frame(width: hole.width, height: hole.height)
                    VStack(alignment: .leading, spacing: 12) {
                        Text((fc?.name ?? "") + (cur.map { " · \(hm($0.start))–\(hm($0.end))" } ?? "")).font(.system(size: 21, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby).lineLimit(1)
                        Text(cur?.title ?? "Brak informacji o programie").font(.system(size: 46, weight: .heavy)).lineLimit(2)
                        if let n = items.first(where: { c in cur.map { c.start >= $0.end } ?? false }) {
                            Text("Potem: \(hm(n.start)) \(n.title)").font(.system(size: 26)).foregroundStyle(soft).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: hole.height, alignment: .leading)
                    TimelineView(.periodic(from: .now, by: 20)) { c in Text(hm(c.date)).font(.system(size: 44, weight: .heavy)).monospacedDigit() }
                }
                GeometryReader { g in
                    let labelW: CGFloat = 330
                    let tw = g.size.width - labelW
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 0) {
                            Text("PROGRAM").font(.system(size: 21, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby).frame(width: labelW, alignment: .leading)
                            ForEach(0..<4, id: \.self) { i in
                                Text(hm(guideStart.addingTimeInterval(Double(i) * 1800))).font(.system(size: 24, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(Color(hex: "#D2D2D7")).frame(width: tw / 4, alignment: .leading)
                            }
                        }
                        .frame(height: 40)
                        .overlay(alignment: .bottom) { Rectangle().fill(line).frame(height: 1) }
                        ScrollViewReader { sv in
                            ScrollView {
                                LazyVStack(spacing: 8) {
                                    ForEach(listRows) { ch in
                                        Button {
                                            if ch.id != p.channel?.id { p.playLive(ch, in: p.list) }
                                            closePanel()
                                        } label: {
                                            HStack(spacing: 0) {
                                                Logo(url: ch.icon, name: ch.name).frame(width: 124, height: 66)
                                                Text(ch.name).font(.system(size: 20, weight: .semibold)).lineLimit(2).padding(.horizontal, 12).frame(width: labelW - 124 - 18, alignment: .leading)
                                                GuideLane(items: guideEpg[ch.id] ?? [], start: guideStart, span: guideSpan).frame(width: max(10, tw - 18), height: 66)
                                            }
                                        }
                                        .buttonStyle(CardStyle(selected: ch.id == p.channel?.id, radius: 14, padH: 9, padV: 8, scale: 1.0))
                                        .focused($focus, equals: .g(ch.id))
                                        .onMoveCommand { d in
                                            if d == .right { guideStart = guideStart.addingTimeInterval(1800); touched = Date() }
                                            else if d == .left, guideStart.timeIntervalSinceNow > -3600 { guideStart = guideStart.addingTimeInterval(-1800); touched = Date() }
                                        }
                                        .task(id: ch.id) { if guideEpg[ch.id] == nil { guideEpg[ch.id] = await GuideEpg.shared.get(ch) } }
                                        .id(ch.id)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
                        }
                        HStack(spacing: 30) { hint("▲▼", "kanał"); hint("◀▶", "godzina"); hint("OK", "oglądaj"); hint("Wstecz", "zamknij") }
                    }
                }
            }
            .padding(.horizontal, 64).padding(.top, 44).padding(.bottom, 26)
        }
        .focusSection()
        .onChange(of: focus) { f in
            if case .g(let id)? = f, let c = listRows.first(where: { $0.id == id }) { guideFocus = c }
        }
    }

    // MARK: opcje kanału
    private func openOptions() {
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .options }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .opt(0) }
    }
    private func opt(_ i: Int, _ t: String, _ d: String, _ v: String, _ action: @escaping () -> Void) -> some View {
        Button { touched = Date(); action() } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t).font(.system(size: 28, weight: .bold))
                    Text(d).font(.system(size: 20)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(v).font(.system(size: 24, weight: .bold)).lineLimit(1)
            }
        }
        .buttonStyle(CardStyle(radius: 16, padH: 22, padV: 11, scale: 1.0))
        .focused($focus, equals: .opt(i))
    }
    private var optionsPanel: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 12) {
                Text(p.channel?.name ?? "").font(.system(size: 21, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby).lineLimit(1)
                Text("Opcje kanału").font(.system(size: 40, weight: .heavy)).padding(.bottom, 6)
                if p.timeshift { opt(8, "Wróć do nadawania", "oglądasz z opóźnieniem po pauzie", "włącz") { p.backToLive(); closePanel() } }
                opt(0, "Poprzedni kanał", "wróć do ostatnio oglądanego", "włącz") { p.prevChannel(); closePanel() }
                opt(7, "Zaznacz przycięcie", "zapisuje tę chwilę w raporcie", "zaznacz") { p.markGlitch(); closePanel() }
                opt(1, "Źródło", p.alts.isEmpty ? "ten kanał ma jedno źródło" : "zapasowych: \(p.alts.count), także z innego konta", p.alts.isEmpty ? "–" : "zmień") { p.switchAlt() }
                opt(2, "Dźwięk", "ścieżki dźwięku tego kanału", "\(max(p.audioTracks.count, 1))") { audio = true }
                opt(3, "Napisy", "napisy nadawane z kanałem", p.subTracks.isEmpty ? "brak" : "\(p.subTracks.count)") { subs = true }
                if let ch = p.channel {
                    opt(4, "Ulubione", "kanał na liście ulubionych", store.isFav("live", String(ch.id)) ? "tak" : "nie") { store.toggleFav("live", String(ch.id)) }
                }
                opt(5, "Opóźnienie", "działa od następnego włączenia kanału", store.settings.latency == .low ? "minimalne" : store.settings.latency == .balanced ? "zrównoważone" : "stabilne") {
                    let all = LatencyMode.allCases
                    store.settings.latency = all[((all.firstIndex(of: store.settings.latency) ?? 0) + 1) % all.count]
                }
                opt(6, "Odtwarzacz", "dla tego kanału: Apple albo VLC (VLC zwykle bliżej nadawania)", p.engineChoice == "apple" ? "Apple" : p.engineChoice == "vlc" ? "VLC" : "auto") { p.cycleEngine() }
                opt(7, "Program kanału", "audycje na najbliższe godziny", "otwórz") { epgSheet = true }
                Text([st.streamLabel, "zapas \(st.cushion.s1) s", p.engineName].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 20)).foregroundStyle(soft).lineLimit(1).padding(.top, 6)
                Spacer()
                HStack(spacing: 26) { hint("▲▼", "opcja"); hint("OK", "zmień"); hint("Wstecz", "zamknij") }
            }
            .padding(.leading, 40).padding(.trailing, 64).padding(.top, 44).padding(.bottom, 28)
            .frame(width: 700)
            .background(panelBg)
            .overlay(alignment: .leading) { Rectangle().fill(line).frame(width: 1) }
            .focusSection()
        }
    }

    private var epgList: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Program · \(p.title)").font(.system(size: 38, weight: .bold))
            if p.epg.isEmpty { EmptyState(icon: "list.bullet.rectangle", text: "Brak programu TV dla tego kanału") }
            ForEach(Array(p.epg.enumerated()), id: \.offset) { i, e in
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text("\(hm(e.start)) – \(hm(e.end))").monospacedDigit().foregroundStyle(i == 0 ? W.accentRubyLight : W.textSecondary).frame(width: 230, alignment: .leading)
                    Text(e.title).fontWeight(i == 0 ? .bold : .regular).lineLimit(2)
                }
                .font(.system(size: 28))
            }
            Button("Zamknij") { epgSheet = false }.buttonStyle(PillStyle(primary: true)).padding(.top, 20)
        }
        .padding(W.marginH)
    }
}

/// Wiersz listy: nazwa kanału i bieżąca audycja z postępem.
struct OsdRow: View {
    let ch: Channel
    @State private var now: EpgItem?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ch.name).font(.system(size: 27, weight: .bold)).lineLimit(1)
            if let e = now {
                Text(e.title).font(.system(size: 20)).foregroundStyle(.secondary).lineLimit(1)
                ThinProgress(value: Date().timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))).frame(height: 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: ch.id) { now = await NowEpg.shared.get(ch.id) }
    }
}

/// Jeden wiersz przewodnika: audycje ułożone na osi czasu.
struct GuideLane: View {
    let items: [EpgItem]
    let start: Date
    let span: Double
    var body: some View {
        GeometryReader { g in
            let end = start.addingTimeInterval(span)
            ZStack(alignment: .topLeading) {
                if items.isEmpty {
                    Text("brak programu").font(.system(size: 20)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(.leading, 14)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, e in
                    if e.end > start && e.start < end {
                        let a = max(e.start, start).timeIntervalSince(start) / span, b = min(e.end, end).timeIntervalSince(start) / span
                        let x = g.size.width * CGFloat(a), w = max(4, g.size.width * CGFloat(b - a) - 6)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(e.title).font(.system(size: 22, weight: .bold)).lineLimit(1)
                            Text("\(hm(e.start))–\(hm(e.end))").font(.system(size: 17)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(.horizontal, w > 60 ? 14 : 2)
                        .frame(width: w, height: g.size.height, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.gray.opacity(0.22)))
                        .clipped()
                        .offset(x: x)
                    }
                }
                let n = Date().timeIntervalSince(start) / span
                if n > 0 && n < 1 { Rectangle().fill(W.live).frame(width: 3, height: g.size.height).offset(x: g.size.width * CGFloat(n)) }
            }
        }
    }
}
