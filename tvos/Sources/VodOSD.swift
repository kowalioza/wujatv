import SwiftUI

/// Odtwarzacz filmów i seriali w stylu odtwarzacza Live TV (wariant A + wspólne panele).
/// ◀▶ – przewijanie 10 / 30 s, OK albo Play/Pauza – pauza, ▲ – dźwięk i napisy, ▼ – odcinki (seriale),
/// Wstecz – zamyka panel, a bez panelu kończy oglądanie.
struct VodOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store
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

    private let panelBg = Color(hex: "#0C0C10")
    private let line = Color(hex: "#2E2E36")
    private let soft = Color(hex: "#B4B4BA")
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

            SubtitleLayer(raised: panel == .banner)
            if st.stalled { ProgressView().scaleEffect(1.6) }
            if !p.notice.isEmpty {
                Text(p.notice).font(.system(size: 24, weight: .medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 30).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(panelBg.opacity(0.92)))
                    .frame(maxWidth: 1300).frame(maxHeight: .infinity, alignment: .top).padding(.top, 120)
            }
            switch panel {
            case .none: EmptyView()
            case .banner: banner.transition(.opacity)
            case .episodes: episodesPanel.transition(.move(edge: .leading))
            case .options: optionsPanel.transition(.move(edge: .trailing))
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
    private func hint(_ k: String, _ t: String) -> some View {
        (Text(k).foregroundColor(W.accentRuby).fontWeight(.bold) + Text("  " + t).foregroundColor(Color(hex: "#D2D2D7"))).font(.system(size: 21))
    }
    private func tag(_ t: String) -> some View {
        Text(t).font(.system(size: 19, weight: .bold)).foregroundStyle(Color(hex: "#D2D2D7"))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(soft, lineWidth: 2))
    }
    private var title: String { cleanTitle(p.vodShowName).title }
    private var episodeTitle: String? {
        if let e = p.vodEpisode { return e.title }
        // tytuł bez listy odcinków: to, co po „SxEy ”
        guard let r = p.title.range(of: #"S\d+E\d+\s*"#, options: .regularExpression) else { return nil }
        let t = String(p.title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
    private func poster(_ w: CGFloat, _ h: CGFloat) -> some View {
        ZStack {
            Color(hex: "#2C3646")
            Text(title.uppercased()).font(.system(size: 14, weight: .heavy)).multilineTextAlignment(.center).foregroundStyle(Color(hex: "#DDE3EC")).padding(8)
            ArtImage(url: p.vodImage, name: p.vodShowName, kind: isSeries ? "s" : "m", maxPixel: 400)
        }
        .frame(width: w, height: h).clipped()
    }
    private var statusLine: String {
        var parts: [String] = []
        if p.paused { parts.append("Pauza") }
        parts.append(st.duration > 0 ? "Pozostało \(Int(remaining / 60)) min · koniec o \(endsAt)" : "Wczytywanie…")
        if p.rate != 1 { parts.append("szybkość " + rateLabel(p.rate)) }
        return parts.joined(separator: " · ")
    }
    private func mins(_ s: Int?) -> String? { s.map { "\(max(1, $0 / 60)) min" } }

    // MARK: pasek (wariant A)
    private var banner: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 14) {
                    if p.paused { Image(systemName: "pause.fill").font(.system(size: 22)) }
                    Text(isSeries ? "SERIAL" : "FILM").font(.system(size: 22, weight: .heavy)).tracking(1.5).foregroundStyle(W.accentRuby)
                    if let se = p.vodSeasonEp { Text("S\(se.0) · O\(se.1)").font(.system(size: 24, weight: .bold)) }
                    if st.duration > 0 { Text("koniec o \(endsAt)").font(.system(size: 24)).foregroundStyle(soft) }
                }
                .padding(.horizontal, 20).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg))
                Spacer()
                TimelineView(.periodic(from: .now, by: 20)) { c in Text(hm(c.date)).font(.system(size: 30, weight: .bold)).monospacedDigit() }
                    .padding(.horizontal, 22).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg))
            }
            Spacer()
            if let n = p.nextEpisode {
                HStack(spacing: 16) {
                    Text("▼").font(.system(size: 20, weight: .heavy)).foregroundStyle(W.accentRuby)
                    Text("NASTĘPNY").font(.system(size: 20, weight: .bold)).tracking(1.5).foregroundStyle(Color(hex: "#9A9AA1"))
                    Text("O\(n.num) · \(n.title)" + (mins(n.secs).map { " · \($0)" } ?? "")).font(.system(size: 24, weight: .semibold)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(1)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: 760, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(panelBg.opacity(0.9)))
            }
            HStack(spacing: 0) {
                poster(131, 196)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.system(size: 30, weight: .heavy)).lineLimit(2)
                    if let se = p.vodSeasonEp { Text("Sezon \(se.0) · Odcinek \(se.1)").font(.system(size: 21)).foregroundStyle(soft) }
                    if let e = episodeTitle { Text(e).font(.system(size: 22, weight: .semibold)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(1) }
                }
                .padding(.horizontal, 26).frame(width: 360, alignment: .leading).frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
                VStack(alignment: .leading, spacing: 16) {
                    let chips = ext.chips(provider: nil)
                    if !chips.isEmpty {
                        HStack(spacing: 12) { ForEach(chips, id: \.0) { c in RatingChip(source: c.0, value: c.1) } }
                    }
                    HStack(spacing: 18) {
                        Text(ts(st.position)).monospacedDigit()
                        ThinProgress(value: st.duration > 0 ? st.position / st.duration : 0).frame(height: 10)
                        Text(ts(st.duration)).monospacedDigit().foregroundStyle(soft)
                    }
                    .font(.system(size: 26, weight: .bold))
                    Text(statusLine).font(.system(size: 21)).foregroundStyle(soft)
                }
                .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        if st.videoSize.height > 0 { tag(resLabel(st.videoSize)) }
                        if !p.engineName.isEmpty { tag(p.engineName) }
                    }
                    if !p.audioName.isEmpty { Text("Dźwięk: \(p.audioName)").font(.system(size: 20)).foregroundStyle(soft).lineLimit(1) }
                    Text("Napisy: \(p.subName)").font(.system(size: 20)).foregroundStyle(soft).lineLimit(1)
                }
                .padding(.horizontal, 26).frame(width: 340, alignment: .leading).frame(maxHeight: .infinity)
                .overlay(alignment: .leading) { Rectangle().fill(line).frame(width: 1) }
            }
            .frame(height: 196)
            .background(panelBg)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(line, lineWidth: 1))
            HStack(spacing: 32) {
                hint("◀▶", "przewiń 10 / 30 s"); hint("OK", p.paused ? "wznów" : "pauza"); hint("▲", "dźwięk i napisy")
                if isSeries && !p.vodEpisodes.isEmpty { hint("▼", "odcinki") }
                hint("Wstecz", "wyjście")
            }
            .shadow(color: .black, radius: 4)
        }
        .padding(.horizontal, 64).padding(.top, 48).padding(.bottom, 34)
        .allowsHitTesting(false)
    }

    // MARK: odcinki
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
                VStack(spacing: 16) {
                    HStack {
                        Text("◀").font(.system(size: 30, weight: .heavy)).foregroundStyle(W.accentRuby).opacity(ss.count > 1 ? 1 : 0.25)
                        VStack(spacing: 2) {
                            Text("\(title.uppercased()) · SEZON \((ss.firstIndex(of: season) ?? 0) + 1) Z \(max(ss.count, 1))").font(.system(size: 19, weight: .bold)).tracking(2).foregroundStyle(Color(hex: "#9A9AA1")).lineLimit(1)
                            Text("Sezon \(season)").font(.system(size: 38, weight: .heavy))
                        }
                        .frame(maxWidth: .infinity)
                        Text("▶").font(.system(size: 30, weight: .heavy)).foregroundStyle(W.accentRuby).opacity(ss.count > 1 ? 1 : 0.25)
                    }
                    ScrollViewReader { sv in
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(eps) { e in
                                    let cur = e.id == p.vodEpisode?.id
                                    let prog = store.progress("e\(e.id)")
                                    Button {
                                        if cur { closePanel() } else { p.playEpisode(e); closePanel() }
                                    } label: {
                                        HStack(spacing: 20) {
                                            EpisodeThumb(e: e, series: p.vodShowName).frame(width: 144, height: 81)
                                            VStack(alignment: .leading, spacing: 8) {
                                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                                    Text("\(e.num). \(e.title)").font(.system(size: 26, weight: .bold)).lineLimit(1)
                                                    Text(cur ? "oglądasz" : (prog > 0.9 ? "obejrzany" : "")).font(.system(size: 19)).foregroundStyle(.secondary)
                                                }
                                                ThinProgress(value: cur ? (st.duration > 0 ? st.position / st.duration : 0) : prog).frame(height: 5).opacity(cur || prog > 0 ? 1 : 0)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            if let m = mins(e.secs) { Text(m).font(.system(size: 21)).foregroundStyle(.secondary) }
                                        }
                                    }
                                    .buttonStyle(CardStyle(selected: cur, radius: 16, padH: 18, padV: 11, scale: 1.0))
                                    .focused($focus, equals: .ep(e.id))
                                    .onMoveCommand { d in if d == .left { switchSeason(-1) } else if d == .right { switchSeason(1) } }
                                    .id(e.id)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .onAppear { if let id = p.vodEpisode?.id { sv.scrollTo(id, anchor: .center) } }
                    }
                    HStack(spacing: 26) { hint("▲▼", "odcinek"); hint("◀▶", "sezon"); hint("OK", "oglądaj"); hint("Wstecz", "zamknij") }
                }
                .padding(.leading, 64).padding(.trailing, 36).padding(.top, 44).padding(.bottom, 28)
                .frame(width: 860)
                .background(panelBg)
                .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
                .focusSection()
                Spacer()
            }
            if let e = focusedEp ?? p.vodEpisode {
                VStack(alignment: .leading, spacing: 10) {
                    Text("O\(e.num)" + (e.id == p.vodEpisode?.id ? " · OGLĄDASZ · \(ts(st.position))" : "") + (mins(e.secs).map { " · \($0.uppercased())" } ?? ""))
                        .font(.system(size: 20, weight: .bold)).tracking(2).foregroundStyle(W.accentRuby)
                    Text(e.title).font(.system(size: 34, weight: .bold)).lineLimit(1)
                    if let pl = e.plot, !pl.isEmpty { Text(pl).font(.system(size: 23)).foregroundStyle(soft).lineLimit(3) }
                }
                .padding(.horizontal, 30).padding(.vertical, 24)
                .frame(width: 956, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(panelBg))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(line, lineWidth: 1))
                .padding(.leading, 900).padding(.bottom, 64)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: focus) { f in
            if case .ep(let id)? = f, let e = p.vodEpisodes.first(where: { $0.id == id }) { focusedEp = e }
        }
    }

    // MARK: dźwięk i napisy
    private func openOptions() {
        touched = Date()
        withAnimation(.easeOut(duration: 0.2)) { panel = .options }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focus = .opt(0) }
    }
    private func opt(_ i: Int, _ t: String, _ d: String, _ v: String, change: ((Int) -> Void)? = nil, _ action: @escaping () -> Void) -> some View {
        Button { touched = Date(); action() } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t).font(.system(size: 27, weight: .bold))
                    Text(d).font(.system(size: 19)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(change != nil ? "◀ \(v) ▶" : v).font(.system(size: 23, weight: .bold)).lineLimit(1)
            }
        }
        .buttonStyle(CardStyle(radius: 16, padH: 22, padV: 14, scale: 1.0))
        .focused($focus, equals: .opt(i))
        .onMoveCommand { d in
            guard let c = change else { return }
            touched = Date()
            if d == .left { c(-1) } else if d == .right { c(1) }
        }
    }
    private static let rates: [Float] = [0.75, 1, 1.25, 1.5]
    private func cycle(_ v: Int, _ n: Int, _ d: Int) -> Int { (v + d + n) % n }

    private var optionsPanel: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Text(title.uppercased() + (p.vodSeasonEp.map { " · S\($0.0) O\($0.1)" } ?? "")).font(.system(size: 20, weight: .bold)).tracking(1.5).foregroundStyle(W.accentRuby).lineLimit(1)
                Text("Dźwięk i napisy").font(.system(size: 40, weight: .heavy)).padding(.bottom, 6)
                opt(0, "Ścieżka dźwięku", p.audioTracks.count > 1 ? "\(p.audioTracks.count) ścieżki w pliku" : "jedna ścieżka w pliku", p.audioName.isEmpty ? "–" : p.audioName) { audio = true }
                opt(1, "Napisy", p.subsInfo.isEmpty ? "wbudowane albo pobrane z OpenSubtitles" : p.subsInfo, p.subName) { subs = true }
                opt(2, "Przesunięcie napisów", "◀▶ co 0,5 s · zapamiętane dla tego tytułu", String(format: "%+.1f s", p.subShiftNow).replacingOccurrences(of: ".", with: ","),
                    change: { d in p.shiftSubs(Double(d) * 0.5) }) { p.shiftSubs(0.5) }
                opt(3, "Wielkość napisów", "napisy pobrane przez aplikację", AppSettings.subSizes[min(max(store.settings.subSize, 0), 3)],
                    change: { d in store.settings.subSize = cycle(store.settings.subSize, 4, d) }) { store.settings.subSize = cycle(store.settings.subSize, 4, 1) }
                opt(4, "Tło napisów", "napisy pobrane przez aplikację", AppSettings.subBgs[min(max(store.settings.subBg, 0), 2)],
                    change: { d in store.settings.subBg = cycle(store.settings.subBg, 3, d) }) { store.settings.subBg = cycle(store.settings.subBg, 3, 1) }
                opt(5, "Szybkość", "◀▶ zmienia", rateLabel(p.rate),
                    change: { d in let r = Self.rates; p.setRate(r[cycle(r.firstIndex(of: p.rate) ?? 1, r.count, d)]) }) {
                    let r = Self.rates; p.setRate(r[cycle(r.firstIndex(of: p.rate) ?? 1, r.count, 1)])
                }
                if isSeries {
                    opt(6, "Następny odcinek", "włącza się sam po zakończeniu odcinka", store.settings.autoNext ? "tak" : "nie") { store.settings.autoNext.toggle() }
                }
                Text([st.videoSize.height > 0 ? resLabel(st.videoSize) : "", p.engineName].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 19)).foregroundStyle(soft).padding(.top, 6)
                Spacer()
                HStack(spacing: 26) { hint("▲▼", "opcja"); hint("◀▶ / OK", "zmień"); hint("Wstecz", "zamknij") }
            }
            .padding(.leading, 40).padding(.trailing, 64).padding(.top, 44).padding(.bottom, 28)
            .frame(width: 700)
            .background(panelBg)
            .overlay(alignment: .leading) { Rectangle().fill(line).frame(width: 1) }
            .focusSection()
        }
    }

    // MARK: koniec odcinka
    private func nextCard(_ n: Episode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 24) {
                EpisodeThumb(e: n, series: p.vodShowName).frame(width: 256, height: 144)
                VStack(alignment: .leading, spacing: 8) {
                    Text("NASTĘPNY ODCINEK ZA \(Int(remaining.rounded(.up))) S").font(.system(size: 20, weight: .heavy)).tracking(2).foregroundStyle(W.accentRuby)
                    Text(n.title).font(.system(size: 32, weight: .heavy)).lineLimit(2)
                    Text("\(title) · S\(n.season) · O\(n.num)" + (mins(n.secs).map { " · \($0)" } ?? "")).font(.system(size: 21)).foregroundStyle(soft).lineLimit(1)
                }
            }
            .padding(24)
            HStack(spacing: 14) {
                Button { p.playEpisode(n) } label: { Text("Oglądaj teraz") }.buttonStyle(PillStyle(primary: true)).focused($focus, equals: .next(n.num))
                Button { nextDismissed = n.id; focus = .catcher } label: { Text("Zostań przy napisach") }.buttonStyle(PillStyle())
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
            GeometryReader { g in
                Rectangle().fill(W.accentRuby).frame(width: g.size.width * CGFloat(max(0, min(1, 1 - remaining / 20))))
            }
            .frame(height: 6).background(Color(hex: "#3A3A42"))
        }
        .frame(width: 780)
        .background(panelBg)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(line, lineWidth: 1))
        .focusSection()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 64).padding(.bottom, panel == .banner ? 330 : 64)
    }
}

/// „1×”, „1,25×”
func rateLabel(_ r: Float) -> String { String(format: "%g", Double(r)).replacingOccurrences(of: ".", with: ",") + "×" }
