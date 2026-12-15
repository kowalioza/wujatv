import SwiftUI

/// Odtwarzacz Live TV w stylu dekodera. Obraz gra cały czas, a pilot działa bez wchodzenia w menu:
/// ▲▼ – kanał w górę / w dół (z paskiem kanału), OK – lista kanałów, ◀ – przewodnik, ▶ – opcje kanału,
/// Wstecz – zamyka panel, a bez panelu wraca do aplikacji.
struct LiveOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @ObservedObject var lib = Library.shared
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduce
    enum Panel { case none, banner, list, guide, options }
    enum F: Hashable { case catcher, ch(Int), g(Int), opt(Int) }
    @State private var panel: Panel = .banner
    @State private var touched = Date()
    @State private var audio = false
    @State private var subs = false
    @State private var epgSheet = false
    @State private var listCat = ""
    @State private var listRows: [Channel] = []
    /// numery kanałów na pełnej liście (lista w panelu może być oknem dużej listy)
    @State private var listNums: [Int: Int] = [:]
    @State private var guideStart = Date()
    @State private var guideFocus: Channel?
    @State private var guideEpg: [Int: [EpgItem]] = [:]
    @FocusState private var focus: F?

    private var isPanel: Bool { panel == .list || panel == .guide || panel == .options }
    /// okno na obraz kanału w przewodniku – te same współrzędne dla wycięcia w tle i dla p.miniRect
    private let guideHole = CGRect(x: 84, y: 56, width: 492, height: 277)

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

                if let why = p.noSignal { TVNoSignal(why: why, channel: p.channel) }
                else if p.starting, let ch = p.channel { TVStarting(ch: ch) }   // kanał się włącza: logo i kółko zamiast pustego czarnego ekranu
                else if st.stalled { ProgressView().scaleEffect(1.5) }
                if !p.notice.isEmpty { TVNotice(text: p.notice) }
                switch panel {
                case .none: EmptyView()
                case .banner: banner.transition(.opacity)
                case .list: listPanel.transition(reduce ? .opacity : .move(edge: .leading))
                case .guide: guide(geo.size).transition(.opacity)
                case .options: optionsPanel.transition(reduce ? .opacity : .move(edge: .trailing))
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

    // MARK: pasek kanału (Player.png / Pauza.png)
    private func neighbour(_ d: Int) -> Channel? {
        guard p.list.count > 1, let i = p.listIndex else { return nil }
        return p.list[(i + d + p.list.count) % p.list.count]
    }

    private var banner: some View {
        let ch = p.zapPreview ?? p.channel
        return ZStack {
            TVScrim()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 22) {
                    TVLiveBadge(text: p.paused ? "PAUZA" : "NA ŻYWO", color: p.paused ? TV.goldDeep : TV.live)
                    Text("Opóźnienie ok. \(Int(st.cushion.rounded())) s").font(.system(size: 27)).foregroundStyle(TV.text)
                        .shadow(color: .black.opacity(0.6), radius: 6)
                    Spacer()
                    TVClock(font: .system(size: 40, weight: .semibold))
                        .shadow(color: .black.opacity(0.6), radius: 6)
                }
                Spacer()
                neighbours
                HStack(spacing: 0) {
                    channelBlock(ch).frame(width: 316)
                    osdDivider
                    programBlock.padding(.horizontal, 40).frame(maxWidth: .infinity, alignment: .leading)
                    osdDivider
                    techBlock.frame(width: 300)
                }
                .frame(height: 268)
                .tvOSDPanel()
                TVHintBar(items: [(.upDown, "Zmień kanał"), (.ok, "Lista kanałów"), (.left, "Przewodnik"), (.right, "Opcje kanału"),
                                  (p.paused ? TVKey.play : TVKey.pause, p.paused ? "Wznów" : "Pauza"), (.back, "Wyjdź")], spacing: 46)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
                    .shadow(color: .black.opacity(0.7), radius: 6)
            }
            .padding(.horizontal, TV.marginH).padding(.top, TV.marginV).padding(.bottom, 42)
        }
        .allowsHitTesting(false)
    }

    private var osdDivider: some View { Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1).padding(.vertical, 34) }

    /// ▲ i ▼ wskazują kanały, na które przełączą strzałki (ta sama kolejność co p.zap)
    @ViewBuilder private var neighbours: some View {
        let up = neighbour(1), down = neighbour(-1)
        if up != nil || down != nil {
            HStack(spacing: 30) {
                if let n = up { neighbourItem("chevron.up", n) }
                if let n = down { neighbourItem("chevron.down", n) }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: "#10131B").opacity(0.86)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .padding(.bottom, 14)
        }
    }
    private func neighbourItem(_ icon: String, _ n: Channel) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 20, weight: .bold)).foregroundStyle(TV.gold)
            Text(n.name).font(.system(size: 24, weight: .medium)).foregroundStyle(TV.text).lineLimit(1)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func channelBlock(_ ch: Channel?) -> some View {
        VStack(spacing: 18) {
            if let c = ch { Logo(url: c.icon, name: c.name, inset: 0.06, radius: 12).frame(width: 236, height: 112).id(c.id) }
            HStack(spacing: 12) {
                if let i = p.listIndex { Text(String(format: "%02d", i + 1)).foregroundStyle(TV.gold).monospacedDigit() }
                Text(ch?.name ?? p.title).foregroundStyle(TV.text).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.system(size: 27, weight: .semibold))
            .padding(.horizontal, 18)
        }
    }

    /// TERAZ / tytuł / godziny z postępem / POTEM – wyłącznie z EPG i bieżącego czasu.
    private var programBlock: some View {
        let zap = p.zapPreview != nil
        let e: EpgItem? = zap ? p.zapEpg : p.epg.first
        let title = zap ? (p.zapEpg?.title ?? "Przełączam…") : (p.epg.first?.title ?? (p.epgLoaded ? "Brak informacji o programie" : "Wczytuję program…"))
        let next: EpgItem? = (!zap && p.epg.count > 1) ? p.epg[1] : nil
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                TVEyebrow("Teraz")
                Spacer()
                if let e = e {
                    TimelineView(.periodic(from: .now, by: 15)) { c in
                        let left = Int((e.end.timeIntervalSince(c.date) / 60).rounded(.up))
                        Text(left > 0 ? "Do końca \(left) min" : " ").font(.system(size: 23)).foregroundStyle(TV.text2).monospacedDigit()
                    }
                }
            }
            Text(title).font(TVFont.liveTitle).foregroundStyle(TV.text).lineLimit(1).minimumScaleFactor(0.6)
            if let e = e {
                HStack(spacing: 20) {
                    Text(hm(e.start))
                    TVTimeProgress(start: e.start, end: e.end, height: 8)
                    Text(hm(e.end))
                }
                .font(.system(size: 24, weight: .medium)).monospacedDigit().foregroundStyle(TV.text)
            }
            if let n = next {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Text("POTEM").font(.system(size: 20, weight: .bold)).tracking(2).foregroundStyle(TV.text3)
                    Text("\(hm(n.start))  ·  \(n.title)").font(.system(size: 26)).foregroundStyle(TV.text2).lineLimit(1)
                }
            }
        }
    }

    /// Rzeczywiste parametry strumienia; brak danych – element znika.
    private var techBlock: some View {
        let tags = [tvQuality(st.videoSize), st.codec.isEmpty ? nil : String(st.codec.prefix(5))].compactMap { $0 }
        return VStack(spacing: 18) {
            if !tags.isEmpty { HStack(spacing: 10) { ForEach(tags, id: \.self) { TVTag($0) } } }
            if st.fps > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "film").font(.system(size: 20)).foregroundStyle(TV.text2)
                    Text("\(st.fps) kl./s").monospacedDigit()
                }
                .font(.system(size: 24)).foregroundStyle(TV.text)
            }
            Group {
                if p.alts.isEmpty { Text("Jedno źródło") }
                else { Text("Źródła zapasowe  ") + Text("\(p.alts.count)").foregroundColor(TV.gold).fontWeight(.bold) }
            }
            .font(.system(size: 23)).foregroundStyle(TV.text2)
        }
        .padding(.horizontal, 20)
    }

    // MARK: lista kanałów (Kanaly.png)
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
    /// numer = miejsce na pełnej liście (tylko do wyświetlenia)
    private func numbers(_ l: [Channel]) -> [Int: Int] {
        Dictionary(l.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
    }
    private func openList() {
        listRows = window(p.list)
        listNums = numbers(p.list)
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
        let full = rows(for: n.id)
        listRows = window(full)
        listNums = numbers(full)
        touched = Date()
        if let f = listRows.first?.id { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus = .ch(f) } }
    }
    private var catTitle: String {
        if let c = lib.liveCats.first(where: { $0.id == listCat }) { return store.name(store.editKey("live", "cats"), c.id, c.name) }
        return "Bieżąca lista"
    }

    private var listPanel: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                TVPanelHeader(eyebrow: "Lista kanałów", title: "Telewizja na żywo")
                TVSelectorBar(title: catTitle, enabled: cats.count > 1)
                ScrollViewReader { sv in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(listRows) { ch in
                                let playing = ch.id == p.channel?.id
                                Button {
                                    if ch.id != p.channel?.id { p.playLive(ch, in: listCat.isEmpty ? p.list : rows(for: listCat)) }
                                    closePanel()
                                } label: {
                                    TVChannelLine(ch: ch, num: listNums[ch.id], playing: playing)
                                }
                                .buttonStyle(TVRowStyle(playing: playing, radius: 18, padH: 20, padV: 14))
                                .focused($focus, equals: .ch(ch.id))
                                .onMoveCommand { d in if d == .left { switchCat(-1) } else if d == .right { switchCat(1) } }
                                .id(ch.id)
                            }
                        }
                        .padding(.vertical, 8).padding(.horizontal, 4)
                    }
                    .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
                }
                TVHintBar(items: [(.upDown, "Kanał"), (.leftRight, "Kategoria"), (.ok, "Oglądaj"), (.back, "Zamknij")], spacing: 32)
                    .frame(maxWidth: .infinity)
            }
            .padding(.leading, 80).padding(.trailing, 44).padding(.top, 62).padding(.bottom, 44)
            .frame(width: TV.sideWidth)
            .background(TVSheetBackground(edge: .leading))
            .focusSection()
            Spacer()
        }
        .ignoresSafeArea()
    }

    // MARK: przewodnik (EPG.png)
    private func openGuide(_ size: CGSize) {
        listRows = window(p.list)
        let t = Date().timeIntervalSince1970
        guideStart = Date(timeIntervalSince1970: (t / 1800).rounded(.down) * 1800)
        guideFocus = p.channel
        touched = Date()
        p.miniRect = guideHole
        withAnimation(.easeOut(duration: 0.2)) { panel = .guide }
        let id = p.channel?.id ?? listRows.first?.id ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .g(id) }
    }
    private let guideSpan: Double = 7200

    private func guide(_ size: CGSize) -> some View {
        let hole = guideHole
        let fc = guideFocus ?? p.channel
        let items = fc.flatMap { guideEpg[$0.id] } ?? []
        let cur = items.first { $0.start <= Date() && $0.end > Date() } ?? items.first
        let next = items.first(where: { c in cur.map { c.start >= $0.end } ?? false })
        return ZStack(alignment: .topLeading) {
            // tło z „oknem” na obraz kanału (obraz to ta sama warstwa odtwarzacza, przesunięta przez p.miniRect)
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRoundedRect(in: hole, cornerSize: CGSize(width: 20, height: 20))
            }
            .fill(LinearGradient(colors: [Color(hex: "#151926"), TV.bg], startPoint: .top, endPoint: .bottom), style: FillStyle(eoFill: true))
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                .frame(width: hole.width, height: hole.height).offset(x: hole.minX, y: hole.minY)
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 44) {
                    Color.clear.frame(width: hole.width, height: hole.height)
                    VStack(alignment: .leading, spacing: 14) {
                        TVEyebrow("Przewodnik TV  /  " + dayLabel(guideStart))
                        Text(cur?.title ?? "Brak informacji o programie").font(.system(size: 58, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            Text(fc?.name ?? "").foregroundStyle(TV.text).lineLimit(1)
                            if let c = cur { Text("\(hm(c.start)) – \(hm(c.end))").monospacedDigit().foregroundStyle(TV.text2) }
                        }
                        .font(.system(size: 34, weight: .semibold))
                        if let n = next {
                            Text("Potem   \(hm(n.start))   ·   \(n.title)").font(.system(size: 27)).foregroundStyle(TV.text2).lineLimit(1)
                        }
                    }
                    .padding(.top, 30)
                    .frame(maxWidth: .infinity, maxHeight: hole.height, alignment: .topLeading)
                    TVClock(font: .system(size: 40, weight: .semibold))
                }
                GeometryReader { g in
                    let labelW: CGFloat = 350
                    let tw = g.size.width - labelW
                    VStack(alignment: .leading, spacing: 10) {
                        ZStack(alignment: .topLeading) {
                            HStack(spacing: 0) {
                                TVEyebrow("Kanały").frame(width: labelW, alignment: .leading)
                                ForEach(0..<4, id: \.self) { i in
                                    Text(hm(guideStart.addingTimeInterval(Double(i) * 1800))).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                                        .foregroundStyle(TV.text2).frame(width: tw / 4, alignment: .leading)
                                }
                            }
                            // bieżąca godzina na osi
                            let n = Date().timeIntervalSince(guideStart) / guideSpan
                            if n > 0 && n < 1 {
                                Circle().fill(TV.live).frame(width: 14, height: 14)
                                    .offset(x: labelW + tw * CGFloat(n) - 7, y: 36)
                            }
                        }
                        .frame(height: 50)
                        ScrollViewReader { sv in
                            ScrollView {
                                LazyVStack(spacing: 10) {
                                    ForEach(listRows) { ch in
                                        Button {
                                            if ch.id != p.channel?.id { p.playLive(ch, in: p.list) }
                                            closePanel()
                                        } label: {
                                            HStack(spacing: 0) {
                                                HStack(spacing: 16) {
                                                    Logo(url: ch.icon, name: ch.name, inset: 0.08).frame(width: 96, height: 54)
                                                    Text(ch.name).font(.system(size: 25, weight: .semibold)).lineLimit(1)
                                                }
                                                .padding(.leading, 20)
                                                .frame(width: labelW, alignment: .leading)
                                                TVGuideLane(items: guideEpg[ch.id] ?? [], start: guideStart, span: guideSpan).frame(width: max(10, tw), height: 80)
                                            }
                                        }
                                        .buttonStyle(TVGuideRowStyle())
                                        .focused($focus, equals: .g(ch.id))
                                        .onMoveCommand { d in
                                            if d == .right { guideStart = guideStart.addingTimeInterval(1800); touched = Date() }
                                            else if d == .left, guideStart.timeIntervalSinceNow > -3600 { guideStart = guideStart.addingTimeInterval(-1800); touched = Date() }
                                        }
                                        .task(id: ch.id) { if guideEpg[ch.id] == nil { guideEpg[ch.id] = await GuideEpg.shared.get(ch) } }
                                        .id(ch.id)
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                            .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
                        }
                        TVHintBar(items: [(.upDown, "Kanał"), (.leftRight, "Czas co 30 min"), (.ok, "Oglądaj"), (.back, "Zamknij")], spacing: 50)
                            .frame(maxWidth: .infinity).padding(.top, 6)
                    }
                }
            }
            .padding(.horizontal, TV.marginH).padding(.top, hole.minY).padding(.bottom, 40)
        }
        .focusSection()
        .onChange(of: focus) { f in
            if case .g(let id)? = f, let c = listRows.first(where: { $0.id == id }) { guideFocus = c }
        }
    }

    private func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Dzisiaj" }
        if cal.isDateInTomorrow(d) { return "Jutro" }
        if cal.isDateInYesterday(d) { return "Wczoraj" }
        let f = DateFormatter(); f.locale = Locale(identifier: "pl_PL"); f.dateFormat = "EEEE d MMMM"
        return f.string(from: d)
    }

    // MARK: opcje kanału (Opcje.png)
    private func openOptions() {
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .options }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .opt(0) }
    }
    private func opt(_ i: Int, _ icon: String, _ t: String, _ v: String, chevron: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button { touched = Date(); action() } label: {
            TVOptionLine(icon: icon, title: t, value: v, chevron: chevron)
        }
        .buttonStyle(TVRowStyle(radius: 16, padH: 22, padV: 13))
        .focused($focus, equals: .opt(i))
    }
    /// opis pomocniczy zaznaczonej opcji (te same opisy co wcześniej pod nazwą opcji)
    private var optDescription: String {
        guard case .opt(let i)? = focus else { return "" }
        switch i {
        case 8: return "Oglądasz z opóźnieniem po pauzie – wróć do bieżącej transmisji."
        case 0: return "Wróć do ostatnio oglądanego kanału."
        case 7: return "Zapisuje tę chwilę w raporcie diagnostycznym."
        case 1: return p.alts.isEmpty ? "Ten kanał ma jedno źródło." : "Zapasowych źródeł: \(p.alts.count), także z innego konta."
        case 2: return "Ścieżki dźwięku tego kanału."
        case 3: return "Napisy nadawane z kanałem."
        case 4: return "Kanał na liście ulubionych."
        case 5: return "Działa od następnego włączenia kanału."
        case 6: return "Dla tego kanału: Apple albo VLC (VLC zwykle bliżej nadawania)."
        case 9: return "Audycje na najbliższe godziny."
        default: return ""
        }
    }
    private var prevName: String {
        let ids = store.recentCh[store.currentId ?? "-"] ?? []
        return ids.dropFirst().first.flatMap { lib.chById[$0]?.name } ?? "–"
    }

    private var optionsPanel: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 20) {
                TVPanelHeader(eyebrow: p.channel?.name ?? "", title: "Opcje kanału")
                ScrollView {
                    VStack(spacing: 4) {
                        if p.timeshift { opt(8, "dot.radiowaves.left.and.right", "Wróć do nadawania", "Na żywo") { p.backToLive(); closePanel() } }
                        opt(0, "backward.end", "Poprzedni kanał", prevName) { p.prevChannel(); closePanel() }
                        opt(7, "exclamationmark.circle", "Zaznacz przycięcie", "") { p.markGlitch(); closePanel() }
                        opt(1, "square.stack.3d.up", "Źródło", p.alts.isEmpty ? "Jedno" : "Zapasowe: \(p.alts.count)") { p.switchAlt() }
                        opt(2, "waveform", "Dźwięk", p.audioTracks.count > 1 ? "Ścieżki: \(p.audioTracks.count)" : "Jedna ścieżka") { audio = true }
                        opt(3, "captions.bubble", "Napisy", p.subTracks.isEmpty ? "Brak" : "Dostępne: \(p.subTracks.count)") { subs = true }
                        if let ch = p.channel {
                            opt(4, store.isFav("live", String(ch.id)) ? "heart.fill" : "heart", "Ulubione", store.isFav("live", String(ch.id)) ? "Tak" : "Nie") { store.toggleFav("live", String(ch.id)) }
                        }
                        opt(5, "stopwatch", "Opóźnienie", store.settings.latency == .low ? "Minimalne" : store.settings.latency == .balanced ? "Zrównoważone" : "Stabilne") {
                            let all = LatencyMode.allCases
                            store.settings.latency = all[((all.firstIndex(of: store.settings.latency) ?? 0) + 1) % all.count]
                        }
                        opt(6, "play.rectangle", "Odtwarzacz", p.engineChoice == "apple" ? "Apple" : p.engineChoice == "vlc" ? "VLC" : "Auto") { p.cycleEngine() }
                        opt(9, "calendar", "Program kanału", "", chevron: true) { epgSheet = true }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 4)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(optDescription).font(.system(size: 24)).foregroundStyle(TV.text2).lineLimit(2).frame(minHeight: 30, alignment: .topLeading)
                    Text([st.streamLabel, "zapas \(st.cushion.s1) s", p.engineName].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 21)).foregroundStyle(TV.text3).lineLimit(1)
                }
                TVHintBar(items: [(.upDown, "Opcja"), (.ok, "Wybierz"), (.back, "Zamknij")], spacing: 36)
                    .frame(maxWidth: .infinity)
            }
            .padding(.leading, 48).padding(.trailing, 80).padding(.top, 62).padding(.bottom, 44)
            .frame(width: TV.sideWidth)
            .background(TVSheetBackground(edge: .trailing))
            .focusSection()
        }
        .ignoresSafeArea()
    }

    private var epgList: some View {
        VStack(alignment: .leading, spacing: 20) {
            TVPanelHeader(eyebrow: "Program kanału", title: p.title)
            if p.epg.isEmpty { TVEmpty(icon: "list.bullet.rectangle", text: "Brak programu TV dla tego kanału") }
            ForEach(Array(p.epg.enumerated()), id: \.offset) { i, e in
                HStack(alignment: .firstTextBaseline, spacing: 28) {
                    Text("\(hm(e.start)) – \(hm(e.end))").monospacedDigit().foregroundStyle(i == 0 ? TV.gold : TV.text2).frame(width: 230, alignment: .leading)
                    Text(e.title).fontWeight(i == 0 ? .bold : .regular).lineLimit(2)
                }
                .font(.system(size: 28))
            }
            Button("Zamknij") { epgSheet = false }.buttonStyle(TVButtonStyle(kind: .primary)).padding(.top, 20)
        }
        .padding(TV.marginH)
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

/// Wiersz przewodnika: cały wiersz to jeden przycisk (fokus całego wiersza jak dotąd); zaznaczony – jasna powierzchnia.
struct TVGuideRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { GuideRowBody(configuration: configuration) }
    struct GuideRowBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            configuration.label
                .foregroundStyle(focused ? TV.focusText : TV.text)
                .background(shape.fill(focused ? TV.focus : TV.card.opacity(0.75)))
                .clipShape(shape)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 16, y: 8)
                .animation(TV.focusAnim(reduce), value: focused)
        }
    }
}

/// Jeden wiersz przewodnika: audycje ułożone proporcjonalnie na osi czasu; bieżąca – złoty akcent, teraz – czerwony znacznik.
struct TVGuideLane: View {
    let items: [EpgItem]
    let start: Date
    let span: Double
    @Environment(\.isFocused) private var focused
    var body: some View {
        GeometryReader { g in
            let end = start.addingTimeInterval(span)
            let now = Date()
            ZStack(alignment: .topLeading) {
                if items.isEmpty {
                    Text("Brak informacji o programie").font(.system(size: 22)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(.leading, 22)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, e in
                    if e.end > start && e.start < end {
                        let a = max(e.start, start).timeIntervalSince(start) / span, b = min(e.end, end).timeIntervalSince(start) / span
                        let x = g.size.width * CGFloat(a), w = max(4, g.size.width * CGFloat(b - a))
                        let airing = e.start <= now && e.end > now
                        ZStack(alignment: .leading) {
                            Rectangle().fill(airing ? (focused ? TV.gold : TV.gold.opacity(0.16)) : Color.clear)
                            Rectangle().fill(focused ? Color.black.opacity(0.10) : Color.white.opacity(0.08)).frame(width: 1.5).frame(maxHeight: .infinity)
                            if w > 70 {
                                Text(e.title).font(.system(size: 24, weight: airing ? .semibold : .medium)).lineLimit(1)
                                    .foregroundStyle(focused ? TV.focusText : (airing ? TV.gold : TV.text))
                                    .padding(.horizontal, 20)
                            }
                        }
                        .frame(width: w, height: g.size.height)
                        .clipped()
                        .offset(x: x)
                    }
                }
                let n = now.timeIntervalSince(start) / span
                if n > 0 && n < 1 {
                    Rectangle().fill(TV.live.opacity(0.85)).frame(width: 2.5, height: g.size.height).offset(x: g.size.width * CGFloat(n) - 1)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// Jeden wiersz przewodnika: audycje ułożone na osi czasu (dotychczasowy wygląd – zostaje dla zgodności).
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
