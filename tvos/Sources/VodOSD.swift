import SwiftUI

/// Odtwarzacz filmów i seriali – kinowy pasek na dole ekranu i wspólne panele.
/// ◀▶ – przewijanie 10 / 30 s, OK albo Play/Pauza – pauza, ▲ – dźwięk i napisy, ▼ – odcinki (seriale),
/// Wstecz – zamyka panel, a bez panelu kończy oglądanie.
struct VodOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduce
    enum Panel { case none, banner, episodes, options }
    enum F: Hashable { case catcher, ep(String), opt(Int), next(Int) }
    @State private var panel: Panel = .banner
    @State private var touched = Date()
    @State private var audio = false
    @State private var subs = false
    @State private var ext = ExtMeta()
    @State private var season = 1
    @State private var focusedEp: Episode?
    @State private var nextDismissed: String?
    @FocusState private var focus: F?

    private var isPanel: Bool { panel == .episodes || panel == .options }
    private var isSeries: Bool { p.vodSeasonEp != nil }
    private var remaining: Double { max(0, st.duration - st.position) }
    /// karta „Następny odcinek” – ostatnie 20 s odcinka
    private var showNext: Bool {
        guard store.settings.autoNext, let n = p.nextEpisode, nextDismissed != n.id, st.duration > 60 else { return false }
        return remaining > 0 && remaining <= 20
    }

    var body: some View {
        ZStack {
            Button {
                touched = Date()
                if EventsModel.shared.due != nil { EventsModel.shared.switchToDue(); return }
                p.togglePause()
                withAnimation(.easeOut(duration: 0.2)) { panel = .banner }
            } label: { Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(InvisibleButtonStyle())
            .focused($focus, equals: .catcher)
            .disabled(isPanel)
            .onMoveCommand { d in
                touched = Date()
                switch d {
                case .left: p.seek(-10); withAnimation(.easeOut(duration: 0.15)) { panel = .banner }
                case .right: p.seek(30); withAnimation(.easeOut(duration: 0.15)) { panel = .banner }
                case .up: openOptions()
                case .down: if isSeries && !p.vodEpisodes.isEmpty { openEpisodes() } else { withAnimation(.easeOut(duration: 0.2)) { panel = .banner } }
                default: break
                }
            }

            if panel == .banner { TVScrim(top: 240, bottom: 640, bottomOpacity: 0.9).transition(.opacity) }
            SubtitleLayer(raised: panel == .banner)
            if st.stalled { ProgressView().scaleEffect(1.5) }
            if !p.notice.isEmpty { TVNotice(text: p.notice) }
            switch panel {
            case .none: EmptyView()
            case .banner: banner.transition(.opacity)
            case .episodes: episodesPanel.transition(reduce ? .opacity : .move(edge: .leading))
            case .options: optionsPanel.transition(reduce ? .opacity : .move(edge: .trailing))
            }
            if showNext && !isPanel, let n = p.nextEpisode { nextCard(n) }
        }
        .onPlayPauseCommand { p.togglePause(); touched = Date(); if panel == .none { panel = .banner } }
        .onExitCommand { if isPanel { closePanel() } else { p.stop() } }
        .onAppear { focus = .catcher; touched = Date() }
        .onChange(of: focus) { _ in touched = Date() }
        .onChange(of: showNext) { v in if v, !isPanel, let n = p.nextEpisode { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focus = .next(n.num) } } }
        .task(id: p.title) {
            panel = .banner; touched = Date()
            ext = ExtMeta()
            ext = await MetaService.shared.get(name: p.vodShowName, series: isSeries, omdbKey: store.settings.omdbKey)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let idle = Date().timeIntervalSince(touched)
                if panel == .banner, idle > 5, !p.paused { withAnimation(.easeOut(duration: 0.3)) { panel = .none } }
                else if isPanel, idle > 60, !audio, !subs { closePanel(); panel = .none }
            }
        }
        .confirmationDialog("Ścieżka dźwięku", isPresented: $audio) {
            ForEach(p.audioTracks, id: \.0) { t in Button(t.1) { p.setAudio(t.0) } }
            if p.audioTracks.isEmpty { Button("Ten plik ma jedną ścieżkę dźwięku") {} }
            Button("Anuluj", role: .cancel) {}
        }
        .confirmationDialog("Napisy", isPresented: $subs) {
            Button("Polskie napisy (dobierz automatycznie)") { p.polishSubs(force: true) }
            Button("Inne napisy (gdy te nie pasują)") { p.polishSubs(force: true, next: true) }
            ForEach(p.subTracks.filter { $0.0 >= 0 }, id: \.0) { t in Button(t.1) { p.setSub(t.0) } }
            Button("Wyłącz napisy") { p.subsOff() }
            Button("Anuluj", role: .cancel) {}
        }
    }

    private func closePanel() {
        withAnimation(.easeOut(duration: 0.2)) { panel = .banner }
        touched = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focus = .catcher }
    }

    // MARK: pomocnicze
    private func ts(_ s: Double) -> String {
        let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    private var endsAt: String { hm(Date().addingTimeInterval(remaining / Double(max(p.rate, 0.25)))) }
    private var title: String { cleanTitle(p.vodShowName).title }
    private var episodeTitle: String? {
        let t = episodeName(p.vodEpisode?.title ?? p.title)
        return t.isEmpty ? nil : t
    }
    private var statusLine: String {
        var parts: [String] = []
        if p.paused { parts.append("Pauza") }
        parts.append(st.duration > 0 ? "Pozostało \(Int(remaining / 60)) min · koniec o \(endsAt)" : "Wczytywanie…")
        if p.rate != 1 { parts.append("szybkość " + rateLabel(p.rate)) }
        return parts.joined(separator: " · ")
    }
    private func mins(_ s: Int?) -> String? { s.map { "\(max(1, $0 / 60)) min" } }

    // MARK: pasek (Serial.png)
    private var banner: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                TVBrand(logo: 64, text: 36)
                Spacer()
                TVClock(font: .system(size: 40, weight: .semibold))
            }
            .shadow(color: .black.opacity(0.6), radius: 6)
            Spacer()
            HStack(alignment: .bottom, spacing: 40) {
                VStack(alignment: .leading, spacing: 8) {
                    if let se = p.vodSeasonEp { TVEyebrow("Sezon \(se.0)  •  Odcinek \(se.1)") } else { TVEyebrow("Film") }
                    Text(title).font(TVFont.vodTitle).foregroundStyle(TV.text).lineLimit(1).minimumScaleFactor(0.55)
                    if isSeries, let e = episodeTitle { Text(e).font(.system(size: 32, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1) }
                    metaLine.padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let n = p.nextEpisode {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("NASTĘPNY").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(TV.text3)
                        Text("O\(n.num) · \(episodeName(n.title))" + (mins(n.secs).map { " · \($0)" } ?? "")).font(.system(size: 23, weight: .medium)).foregroundStyle(TV.text2).lineLimit(1)
                    }
                    .frame(maxWidth: 520, alignment: .trailing)
                }
            }
            HStack(spacing: 22) {
                Image(systemName: p.paused ? "play.fill" : "pause.fill").font(.system(size: 28, weight: .semibold)).frame(width: 34)
                Text(ts(st.position)).monospacedDigit()
                TVProgressBar(value: st.duration > 0 ? st.position / st.duration : 0, height: 8, knob: true)
                Text(ts(st.duration)).monospacedDigit().foregroundStyle(TV.text2)
            }
            .font(.system(size: 28, weight: .medium)).foregroundStyle(TV.text)
            .padding(.top, 24)
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1).padding(.top, 24)
            TVHintBar(items: hints, spacing: 44).frame(maxWidth: .infinity).padding(.top, 22)
        }
        .padding(.horizontal, TV.marginH).padding(.top, TV.marginV).padding(.bottom, 40)
        .allowsHitTesting(false)
    }

    private var hints: [(TVKey, String)] {
        var h: [(TVKey, String)] = [(.left, "10 s"), (.ok, p.paused ? "Wznów" : "Pauza"), (.right, "30 s"), (.up, "Dźwięk i napisy")]
        if isSeries && !p.vodEpisodes.isEmpty { h.append((.down, "Odcinki")) }
        h.append((.back, "Wyjdź"))
        return h
    }

    /// oceny, czas do końca i dane techniczne – tylko gdy są znane
    private var metaLine: some View {
        HStack(spacing: 18) {
            let chips = ext.chips(provider: nil)
            ForEach(chips, id: \.0) { c in RatingChip(source: c.0, value: c.1, compact: true) }
            Text(statusLine).font(.system(size: 23)).foregroundStyle(TV.text2).lineLimit(1)
            if let q = tvQuality(st.videoSize) { TVTag(q, size: 19) }
            if !p.engineName.isEmpty { TVTag(p.engineName, size: 19) }
            Text(([p.audioName.isEmpty ? "" : "Dźwięk: \(p.audioName)", "Napisy: \(p.subName)"]).filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 21)).foregroundStyle(TV.text3).lineLimit(1)
        }
    }

    // MARK: odcinki (Odcinki.png)
    private var seasons: [Int] { Array(Set(p.vodEpisodes.map { $0.season })).sorted() }
    private func openEpisodes() {
        season = p.vodEpisode?.season ?? p.vodSeasonEp?.0 ?? seasons.first ?? 1
        focusedEp = p.vodEpisode
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .episodes }
        let id = p.vodEpisode?.id ?? p.vodEpisodes.first { $0.season == season }?.id ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .ep(id) }
    }
    private func switchSeason(_ d: Int) {
        let ss = seasons
        guard ss.count > 1, let i = ss.firstIndex(of: season) else { return }
        season = ss[(i + d + ss.count) % ss.count]
        touched = Date()
        if let f = p.vodEpisodes.first(where: { $0.season == season }) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus = .ep(f.id) } }
    }

    private var episodesPanel: some View {
        let eps = p.vodEpisodes.filter { $0.season == season }
        let ss = seasons
        return ZStack(alignment: .bottomLeading) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 22) {
                    TVPanelHeader(eyebrow: title, title: "Odcinki")
                    TVSelectorBar(title: "Sezon \(season)" + (ss.count > 1 ? "  ·  \((ss.firstIndex(of: season) ?? 0) + 1) z \(ss.count)" : ""), enabled: ss.count > 1)
                    ScrollViewReader { sv in
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(eps) { e in
                                    let cur = e.id == p.vodEpisode?.id
                                    let prog = store.progress("e\(e.id)")
                                    Button {
                                        if cur { closePanel() } else { p.playEpisode(e); closePanel() }
                                    } label: {
                                        HStack(spacing: 22) {
                                            EpisodeThumb(e: e, series: p.vodShowName).frame(width: 136, height: 77)
                                            VStack(alignment: .leading, spacing: 6) {
                                                Text("\(e.num). \(episodeName(e.title).isEmpty ? "Odcinek \(e.num)" : episodeName(e.title))").font(.system(size: 27, weight: .semibold)).lineLimit(1)
                                                Text(cur ? "Teraz oglądasz" : (prog > 0.9 ? "Obejrzany" : ("Odcinek \(e.num)" + (mins(e.secs).map { " · \($0)" } ?? ""))))
                                                    .font(.system(size: 22)).foregroundStyle(.secondary).lineLimit(1)
                                                TVProgressBar(value: cur ? (st.duration > 0 ? st.position / st.duration : 0) : prog, height: 4).opacity(cur || prog > 0 ? 1 : 0)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            if cur { Image(systemName: "waveform").font(.system(size: 26, weight: .semibold)) }
                                        }
                                    }
                                    .buttonStyle(TVRowStyle(playing: cur, radius: 18, padH: 20, padV: 12))
                                    .focused($focus, equals: .ep(e.id))
                                    .onMoveCommand { d in if d == .left { switchSeason(-1) } else if d == .right { switchSeason(1) } }
                                    .id(e.id)
                                }
                            }
                            .padding(.vertical, 6).padding(.horizontal, 4)
                        }
                        .onAppear { if let id = p.vodEpisode?.id { sv.scrollTo(id, anchor: .center) } }
                    }
                    TVHintBar(items: [(.upDown, "Odcinek"), (.leftRight, "Sezon"), (.ok, "Wybierz"), (.back, "Zamknij")], spacing: 32)
                        .frame(maxWidth: .infinity)
                }
                .padding(.leading, 80).padding(.trailing, 44).padding(.top, 62).padding(.bottom, 44)
                .frame(width: TV.sideWidth)
                .background(TVSheetBackground(edge: .leading))
                .focusSection()
                Spacer()
            }
            // opis zaznaczonego odcinka obok panelu
            if let e = focusedEp ?? p.vodEpisode {
                VStack(alignment: .leading, spacing: 10) {
                    TVEyebrow("Odcinek \(e.num)" + (e.id == p.vodEpisode?.id ? "  ·  oglądasz  ·  \(ts(st.position))" : "") + (mins(e.secs).map { "  ·  \($0)" } ?? ""))
                    Text(episodeName(e.title)).font(.system(size: 36, weight: .bold)).foregroundStyle(TV.text).lineLimit(1)
                    if let pl = e.plot, !pl.isEmpty { Text(pl).font(.system(size: 24)).foregroundStyle(TV.text2).lineLimit(3) }
                }
                .padding(.horizontal, 32).padding(.vertical, 26)
                .frame(width: 980, alignment: .leading)
                .tvOSDPanel(radius: 24)
                .padding(.leading, TV.sideWidth + 60).padding(.bottom, 64)
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .onChange(of: focus) { f in
            if case .ep(let id)? = f, let e = p.vodEpisodes.first(where: { $0.id == id }) { focusedEp = e }
        }
    }

    // MARK: dźwięk i napisy (Napisy.png)
    private func openOptions() {
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .options }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .opt(0) }
    }
    private func opt(_ i: Int, _ icon: String, _ t: String, _ v: String, change: ((Int) -> Void)? = nil, _ action: @escaping () -> Void) -> some View {
        Button { touched = Date(); action() } label: {
            TVOptionLine(icon: icon, title: t, value: v, adjustable: change != nil)
        }
        .buttonStyle(TVRowStyle(radius: 16, padH: 22, padV: 13))
        .focused($focus, equals: .opt(i))
        .onMoveCommand { d in
            guard let c = change else { return }
            touched = Date()
            if d == .left { c(-1) } else if d == .right { c(1) }
        }
    }
    private static let rates: [Float] = [0.75, 1, 1.25, 1.5]
    private func cycle(_ v: Int, _ n: Int, _ d: Int) -> Int { (v + d + n) % n }

    /// opis pomocniczy zaznaczonej opcji (te same opisy co wcześniej pod nazwą opcji)
    private var optDescription: String {
        guard case .opt(let i)? = focus else { return "" }
        switch i {
        case 0: return p.audioTracks.count > 1 ? "\(p.audioTracks.count) ścieżki w pliku." : "Jedna ścieżka w pliku."
        case 1: return p.subsInfo.isEmpty ? "Wbudowane albo pobrane z OpenSubtitles." : p.subsInfo
        case 2: return "Użyj strzałek w lewo i w prawo, aby zmienić wartość. Przesunięcie co 0,5 s, zapamiętane dla tego tytułu."
        case 3, 4: return "Użyj strzałek w lewo i w prawo, aby zmienić wartość. Dotyczy napisów pobranych przez aplikację."
        case 5: return "Użyj strzałek w lewo i w prawo, aby zmienić szybkość odtwarzania."
        case 6: return "Włącza się sam po zakończeniu odcinka."
        default: return ""
        }
    }

    private var optionsPanel: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 20) {
                TVPanelHeader(eyebrow: title + (p.vodSeasonEp.map { "  ·  S\($0.0) O\($0.1)" } ?? ""), title: "Dźwięk i napisy")
                ScrollView {
                    VStack(spacing: 4) {
                        opt(0, "waveform", "Ścieżka dźwięku", p.audioName.isEmpty ? "–" : p.audioName) { audio = true }
                        opt(1, "captions.bubble", "Napisy", p.subName) { subs = true }
                        opt(2, "clock", "Przesunięcie napisów", String(format: "%+.1f s", p.subShiftNow).replacingOccurrences(of: ".", with: ","),
                            change: { d in p.shiftSubs(Double(d) * 0.5) }) { p.shiftSubs(0.5) }
                        opt(3, "textformat.size", "Wielkość napisów", AppSettings.subSizes[min(max(store.settings.subSize, 0), 3)],
                            change: { d in store.settings.subSize = cycle(store.settings.subSize, 4, d) }) { store.settings.subSize = cycle(store.settings.subSize, 4, 1) }
                        opt(4, "square.3.layers.3d", "Tło napisów", AppSettings.subBgs[min(max(store.settings.subBg, 0), 2)],
                            change: { d in store.settings.subBg = cycle(store.settings.subBg, 3, d) }) { store.settings.subBg = cycle(store.settings.subBg, 3, 1) }
                        opt(5, "gauge.with.dots.needle.33percent", "Szybkość", rateLabel(p.rate),
                            change: { d in let r = Self.rates; p.setRate(r[cycle(r.firstIndex(of: p.rate) ?? 1, r.count, d)]) }) {
                            let r = Self.rates; p.setRate(r[cycle(r.firstIndex(of: p.rate) ?? 1, r.count, 1)])
                        }
                        if isSeries {
                            opt(6, "forward.end", "Następny odcinek", store.settings.autoNext ? "Automatycznie" : "Wyłączony") { store.settings.autoNext.toggle() }
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 4)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(optDescription).font(.system(size: 24)).foregroundStyle(TV.text2).lineLimit(3).frame(minHeight: 30, alignment: .topLeading)
                    Text([tvQuality(st.videoSize) ?? "", p.engineName].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 21)).foregroundStyle(TV.text3)
                }
                TVHintBar(items: [(.leftRight, "Zmień"), (.ok, "Wybierz"), (.back, "Zamknij")], spacing: 36)
                    .frame(maxWidth: .infinity)
            }
            .padding(.leading, 48).padding(.trailing, 80).padding(.top, 62).padding(.bottom, 44)
            .frame(width: TV.sideWidth)
            .background(TVSheetBackground(edge: .trailing))
            .focusSection()
        }
        .ignoresSafeArea()
    }

    // MARK: koniec odcinka (Nastepny.png)
    private func nextCard(_ n: Episode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    TVEyebrow("Następny odcinek  ·  za \(Int(remaining.rounded(.up))) s")
                    Text(episodeName(n.title).isEmpty ? "Odcinek \(n.num)" : episodeName(n.title)).font(.system(size: 44, weight: .bold)).foregroundStyle(TV.text).lineLimit(2)
                    Text("\(title) · S\(n.season) · O\(n.num)" + (mins(n.secs).map { " · \($0)" } ?? "")).font(.system(size: 22)).foregroundStyle(TV.text2).lineLimit(1)
                }
                Spacer(minLength: 0)
                EpisodeThumb(e: n, series: p.vodShowName).frame(width: 192, height: 108)
            }
            .padding(.bottom, 24)
            VStack(spacing: 6) {
                Button { p.playEpisode(n) } label: { TVOptionLine(icon: "play", title: "Odtwórz teraz", value: "") }
                    .buttonStyle(TVRowStyle(radius: 16, padH: 22, padV: 10))
                    .focused($focus, equals: .next(n.num))
                Button { nextDismissed = n.id; focus = .catcher } label: { TVOptionLine(icon: "xmark", title: "Anuluj", value: "") }
                    .buttonStyle(TVRowStyle(radius: 16, padH: 22, padV: 10))
            }
            TVProgressBar(value: 1 - remaining / 20, height: 5).padding(.top, 18)
        }
        .padding(34)
        .frame(width: 720)
        .tvOSDPanel(radius: 28)
        .focusSection()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, TV.marginH).padding(.bottom, panel == .banner ? 470 : TV.marginV)
    }
}
