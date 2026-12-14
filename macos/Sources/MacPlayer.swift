import SwiftUI
import AppKit

/// Nakładka odtwarzacza na pełnym ekranie: pokazuje się po ruchu myszy i znika po 3 s.
/// Kanały: dolny pasek, lista kanałów (L), opcje kanału (O), program (P). Filmy i seriale: pasek z przewijaniem i opcje.
struct MacPlayerOverlay: View {
    @EnvironmentObject var store: Store
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var subs = SubsDisplay.shared
    @State private var seekTo: Double?

    private var live: Bool { p.kind == .live }
    private var barOn: Bool { ui.overlay || ui.panel != .none || p.paused }

    var body: some View {
        ZStack {
            // tło łapie mysz: ruch pokazuje nakładkę, dwuklik przełącza pełny ekran, klik zamyka otwarty panel
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { ui.toggleFull() }
                .onTapGesture { if ui.panel != .none { ui.panel = .none } else { ui.poke() } }
            MacPlayerStatus(compact: false).allowsHitTesting(false)
            if !live && !subs.line.isEmpty { subtitle.allowsHitTesting(false) }
            if barOn {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    if live { liveBar } else { vodBar }
                }
                .padding(20)
                .transition(.opacity)
            }
            panels
        }
        .onContinuousHover { _ in ui.poke() }
        .animation(.easeOut(duration: 0.2), value: barOn)
        .animation(.easeOut(duration: 0.2), value: ui.panel)
    }

    // MARK: napisy (pobrane przez aplikację)
    private var subtitle: some View {
        let s = store.settings
        let size: CGFloat = [22, 28, 36, 44][min(max(s.subSize, 0), 3)]
        let outline = s.subBg == 0
        return Text(subs.line)
            .font(.system(size: size, weight: .semibold)).multilineTextAlignment(.center)
            .foregroundStyle(s.subColor == 1 ? Color(hex: "#FFE14D") : Color.white)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 1)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 3, y: 2)
            .padding(.horizontal, outline ? 0 : 14).padding(.vertical, outline ? 0 : 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(s.subBg == 2 ? 1 : (s.subBg == 1 ? 0.55 : 0))))
            .padding(.horizontal, 100)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, barOn ? 170 : (s.subPos == 1 ? 110 : 50))
    }

    // MARK: góra
    private var topBar: some View {
        HStack(spacing: 10) {
            Button { ui.leaveFull() } label: { Label(live && ui.section == .live ? "Wróć do listy" : "Zamknij", systemImage: "chevron.left") }.buttonStyle(MGlass())
            if live {
                HStack(spacing: 8) {
                    Circle().fill(W.live).frame(width: 8, height: 8)
                    Text(p.paused ? "PAUZA" : (p.timeshift ? "Z OPÓŹNIENIEM" : "NA ŻYWO")).font(.system(size: 12, weight: .heavy))
                    Text("zapas \(Int(st.cushion.rounded())) s").font(.system(size: 12)).foregroundStyle(M.soft)
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.bg.opacity(0.85)))
            }
            Spacer()
            Button { ui.panel = ui.panel == .keys ? .none : .keys } label: { Label("Skróty", systemImage: "keyboard") }.buttonStyle(MGlass())
        }
    }

    // MARK: dolny pasek – kanał
    private var liveBar: some View {
        let ch = p.zapPreview ?? p.channel
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                if let c = ch { Logo(url: c.icon, name: c.name, radius: 8).frame(width: 84, height: 50).id(c.id) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(ch?.name ?? p.title).font(.system(size: 20, weight: .heavy)).lineLimit(1)
                    Text(liveLine).font(.system(size: 13)).foregroundStyle(Color(hex: "#D2D2D7")).lineLimit(1)
                }
                Spacer(minLength: 10)
                HStack(spacing: 8) {
                    Button { p.zap(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(MGlass()).help("Poprzedni kanał na liście (↑)")
                    Button { p.zap(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(MGlass()).help("Następny kanał na liście (↓)")
                    Button { p.togglePause() } label: { Image(systemName: p.paused ? "play.fill" : "pause.fill") }.buttonStyle(MGlass()).help("Pauza (spacja)")
                    if p.timeshift { Button("Na żywo") { p.backToLive() }.buttonStyle(MGlass()) }
                    Button("Lista kanałów") { ui.panel = ui.panel == .list ? .none : .list }.buttonStyle(MGlass())
                    Button("Program") { ui.panel = ui.panel == .epg ? .none : .epg }.buttonStyle(MGlass())
                    Button("Opcje") { ui.panel = ui.panel == .options ? .none : .options }.buttonStyle(MGlass())
                    volume
                    Button { ui.toggleFull() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }.buttonStyle(MGlass(primary: true)).help("Pełny ekran (F)")
                }
            }
            if p.zapPreview == nil, let e = p.epg.first {
                HStack(spacing: 12) {
                    Text(hm(e.start)).monospacedDigit()
                    TimelineView(.periodic(from: .now, by: 15)) { c in
                        ThinProgress(value: c.date.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)))
                    }
                    Text(hm(e.end)).monospacedDigit()
                    Text(infoLine).foregroundStyle(M.dim)
                }
                .font(.system(size: 12)).foregroundStyle(Color(hex: "#D2D2D7"))
            } else {
                Text(infoLine).font(.system(size: 12)).foregroundStyle(M.dim)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.panel.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(M.line, lineWidth: 1))
    }
    private var liveLine: String {
        if p.zapPreview != nil { return p.zapEpg?.title ?? "Przełączam…" }
        guard let e = p.epg.first else { return p.epgLoaded ? "Brak informacji o programie" : "Wczytuję program…" }
        if p.epg.count > 1 { return "\(e.title) · potem \(hm(p.epg[1].start)) \(p.epg[1].title)" }
        return e.title
    }
    private var infoLine: String {
        var a: [String] = []
        if !st.streamLabel.isEmpty { a.append(st.streamLabel) }
        if !p.engineName.isEmpty { a.append(p.engineName) }
        if live { a.append(p.alts.isEmpty ? "jedno źródło" : "źródeł zapasowych: \(p.alts.count)") }
        return a.joined(separator: " · ")
    }
    private var volume: some View {
        HStack(spacing: 6) {
            Image(systemName: ui.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 12))
            Slider(value: Binding(get: { ui.volume }, set: { ui.setVolume($0) }), in: 0...1).frame(width: 90).controlSize(.small)
        }
        .padding(.horizontal, 10).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.bg.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
    }

    // MARK: dolny pasek – film / odcinek
    private var vodBar: some View {
        let dur = max(st.duration, 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(vodTitle).font(.system(size: 20, weight: .heavy)).lineLimit(1)
                    Text(infoLine + (p.subsInfo.isEmpty ? "" : " · napisy: \(p.subsInfo)")).font(.system(size: 12)).foregroundStyle(M.dim).lineLimit(1)
                }
                Spacer(minLength: 10)
                HStack(spacing: 8) {
                    Button { p.seek(-10) } label: { Image(systemName: "gobackward.10") }.buttonStyle(MGlass()).help("10 s wstecz (←)")
                    Button { p.togglePause() } label: { Image(systemName: p.paused ? "play.fill" : "pause.fill") }.buttonStyle(MGlass(primary: true)).help("Pauza (spacja)")
                    Button { p.seek(30) } label: { Image(systemName: "goforward.30") }.buttonStyle(MGlass()).help("30 s naprzód (→)")
                    if let n = p.nextEpisode { Button("Następny odcinek") { p.playEpisode(n) }.buttonStyle(MGlass()) }
                    Button("Dźwięk i napisy") { ui.panel = ui.panel == .options ? .none : .options }.buttonStyle(MGlass())
                    volume
                    Button { ui.toggleFull() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(MGlass()).help("Pełny ekran (F)")
                }
            }
            HStack(spacing: 12) {
                Text(clock(seekTo ?? st.position)).monospacedDigit()
                Slider(value: Binding(get: { min(seekTo ?? st.position, dur) }, set: { seekTo = $0 }), in: 0...dur, onEditingChanged: { editing in
                    if !editing, let t = seekTo { p.seek(t - st.position); seekTo = nil }
                })
                .controlSize(.small)
                Text(clock(st.duration)).monospacedDigit()
            }
            .font(.system(size: 12)).foregroundStyle(Color(hex: "#D2D2D7"))
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.panel.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(M.line, lineWidth: 1))
    }
    private var vodTitle: String {
        let name = p.vodShowName.isEmpty ? p.title : p.vodShowName
        let t = cleanTitle(name).title
        if let se = p.vodSeasonEp { return "\(t.isEmpty ? name : t) · S\(se.0) O\(se.1)" }
        return t.isEmpty ? name : t
    }

    // MARK: panele
    @ViewBuilder private var panels: some View {
        switch ui.panel {
        case .none: EmptyView()
        case .options:
            side(.trailing, 340) { if live { liveOptions } else { vodOptions } }.transition(.move(edge: .trailing))
        case .list:
            side(.leading, 380) { MacOverlayList() }.transition(.move(edge: .leading))
        case .epg:
            side(.trailing, 420) { epgPanel }.transition(.move(edge: .trailing))
        case .keys:
            side(.leading, 340) { keysPanel }.transition(.move(edge: .leading))
        }
    }

    private func side<C: View>(_ edge: Alignment, _ w: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(14)
            .frame(width: w)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.panel.opacity(0.96)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(M.line, lineWidth: 1))
            .padding(.top, 70).padding(.bottom, 130).padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
    }

    private func opt(_ t: String, _ d: String, _ v: String, _ action: @escaping () -> Void) -> some View {
        Button { ui.poke(); action() } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 14, weight: .bold))
                    Text(d).font(.system(size: 11)).opacity(0.65).lineLimit(1)
                }
                Spacer()
                Text(v).font(.system(size: 12, weight: .bold)).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(MRow(radius: 8))
    }

    private var liveOptions: some View {
        Group {
            MLabel("OPCJE KANAŁU").padding(.horizontal, 6).padding(.bottom, 4)
            if p.timeshift { opt("Wróć do nadawania", "oglądasz z opóźnieniem po pauzie", "włącz") { p.backToLive(); ui.panel = .none } }
            opt("Poprzedni kanał", "wróć do ostatnio oglądanego (Backspace)", "włącz") { p.prevChannel(); ui.panel = .none }
            opt("Zaznacz przycięcie", "zapisuje tę chwilę w raporcie (M)", "zaznacz") { p.markGlitch(); ui.panel = .none }
            opt("Źródło", p.alts.isEmpty ? "ten kanał ma jedno źródło" : "zapasowych: \(p.alts.count), także z innego konta", p.alts.isEmpty ? "–" : "zmień") { p.switchAlt() }
            trackMenu("Dźwięk", "ścieżki dźwięku tego kanału", p.audioTracks, empty: "Jedna ścieżka dźwięku") { p.setAudio($0) }
            trackMenu("Napisy", "napisy nadawane z kanałem", p.subTracks, empty: "Brak napisów w tym strumieniu") { p.setSub($0) }
            if let ch = p.channel {
                opt("Ulubione", "kanał na liście ulubionych", store.isFav("live", String(ch.id)) ? "tak" : "nie") { store.toggleFav("live", String(ch.id)) }
            }
            opt("Opóźnienie", "działa od następnego włączenia kanału", store.settings.latency == .low ? "minimalne" : store.settings.latency == .balanced ? "zrównoważone" : "stabilne") {
                let all = LatencyMode.allCases
                store.settings.latency = all[((all.firstIndex(of: store.settings.latency) ?? 0) + 1) % all.count]
            }
            opt("Odtwarzacz", "dla tego kanału: Apple albo VLC", p.engineChoice == "apple" ? "Apple" : p.engineChoice == "vlc" ? "VLC" : "auto") { p.cycleEngine() }
            Text(infoLine + " · zapas \(st.cushion.s1) s").font(.system(size: 11)).foregroundStyle(M.dim).padding(.horizontal, 10).padding(.top, 6)
        }
    }

    private func trackMenu(_ t: String, _ d: String, _ tracks: [(Int32, String)], empty: String, _ pick: @escaping (Int32) -> Void) -> some View {
        Menu {
            if tracks.isEmpty { Text(empty) }
            ForEach(tracks, id: \.0) { tr in Button(tr.1) { pick(tr.0) } }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 14, weight: .bold))
                    Text(d).font(.system(size: 11)).opacity(0.65).lineLimit(1)
                }
                Spacer()
                Text(tracks.isEmpty ? "–" : "\(tracks.count)").font(.system(size: 12, weight: .bold))
            }
        }
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 10).padding(.vertical, 7)
    }

    private static let rates: [Float] = [0.75, 1, 1.25, 1.5]
    private var vodOptions: some View {
        Group {
            MLabel("DŹWIĘK I NAPISY").padding(.horizontal, 6).padding(.bottom, 4)
            trackMenu("Ścieżka dźwięku", p.audioName.isEmpty ? "ścieżki w pliku" : p.audioName, p.audioTracks, empty: "Jedna ścieżka w pliku") { p.setAudio($0) }
            opt("Polskie napisy", "dobierz automatycznie z OpenSubtitles", "pobierz") { p.polishSubs(force: true) }
            opt("Inne napisy", "gdy pobrane nie pasują do filmu", "następne") { p.polishSubs(force: true, next: true) }
            trackMenu("Napisy z pliku", p.subName.isEmpty ? "wbudowane w plik" : p.subName, p.subTracks.filter { $0.0 >= 0 }, empty: "Brak napisów w pliku") { p.setSub($0) }
            opt("Wyłącz napisy", p.subsInfo.isEmpty ? "–" : p.subsInfo, "wyłącz") { p.subsOff() }
            opt("Napisy wcześniej", "przesunięcie co 0,5 s", shiftText) { p.shiftSubs(-0.5) }
            opt("Napisy później", "przesunięcie co 0,5 s", shiftText) { p.shiftSubs(0.5) }
            opt("Wielkość napisów", "napisy pobrane przez aplikację", AppSettings.subSizes[min(max(store.settings.subSize, 0), 3)]) { store.settings.subSize = (store.settings.subSize + 1) % 4 }
            opt("Tło napisów", "napisy pobrane przez aplikację", AppSettings.subBgs[min(max(store.settings.subBg, 0), 2)]) { store.settings.subBg = (store.settings.subBg + 1) % 3 }
            opt("Szybkość", "kolejne kliknięcia zmieniają", rateLabel(p.rate)) {
                let r = Self.rates
                p.setRate(r[((r.firstIndex(of: p.rate) ?? 1) + 1) % r.count])
            }
            if p.vodSeasonEp != nil {
                opt("Następny odcinek", "włącza się sam po zakończeniu odcinka", store.settings.autoNext ? "tak" : "nie") { store.settings.autoNext.toggle() }
            }
        }
    }
    private var shiftText: String { String(format: "%+.1f s", p.subShiftNow).replacingOccurrences(of: ".", with: ",") }

    private var epgPanel: some View {
        Group {
            MLabel("PROGRAM · \(p.title.uppercased())").padding(.horizontal, 6).padding(.bottom, 4)
            if p.epg.isEmpty { Text("Brak programu TV dla tego kanału").font(.system(size: 13)).foregroundStyle(M.dim).padding(6) }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(p.epg.enumerated()), id: \.offset) { i, e in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(hm(e.start))–\(hm(e.end))").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(i == 0 ? M.gold : M.dim).frame(width: 86, alignment: .leading)
                            Text(e.title).font(.system(size: 13, weight: i == 0 ? .bold : .regular)).lineLimit(2)
                        }
                    }
                }
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var keysPanel: some View {
        let keys: [(String, String)] = [("Pełny ekran", "F lub dwuklik"), ("Pauza", "Spacja"), ("Kanał w górę / w dół", "↑ / ↓"), ("Poprzedni kanał", "Backspace"),
                                        ("Lista kanałów", "L"), ("Opcje", "O"), ("Program kanału", "P"), ("Zaznacz przycięcie", "M"),
                                        ("Film: przewijanie", "← / →"), ("Głośność", "kółko myszy"), ("Zamknij / wróć", "Esc")]
        return Group {
            MLabel("SKRÓTY KLAWISZOWE").padding(.horizontal, 6).padding(.bottom, 4)
            ForEach(keys, id: \.0) { k in
                HStack { Text(k.0).foregroundStyle(Color(hex: "#D2D2D7")); Spacer(); Text(k.1).fontWeight(.bold) }
                    .font(.system(size: 13)).padding(.horizontal, 6).padding(.vertical, 3)
            }
        }
    }
}

/// Półprzezroczysty przycisk na obrazie.
struct MGlass: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? M.dark : W.textPrimary)
            .padding(.horizontal, 12).frame(minWidth: 34, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(primary ? M.light : M.bg.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(primary ? Color.clear : Color.white.opacity(0.28), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Lista kanałów na obrazie (L): bieżąca lista, klik przełącza kanał.
struct MacOverlayList: View {
    @ObservedObject var p = PlayerModel.shared
    var body: some View {
        let l = window(p.list)
        MLabel("LISTA KANAŁÓW").padding(.horizontal, 6).padding(.bottom, 4)
        ScrollViewReader { sv in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(l) { ch in
                        MacChannelRow(ch: ch, name: ch.name, playing: ch.id == p.channel?.id) {
                            MacUI.shared.poke()
                            if ch.id != p.channel?.id { p.playLive(ch, in: p.list) }
                        }
                        .id(ch.id)
                    }
                }
            }
            .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
        }
    }
    private func window(_ l: [Channel]) -> [Channel] {
        guard l.count > 400 else { return l }
        let i = p.channel.flatMap { c in l.firstIndex(of: c) } ?? 0
        let lo = max(0, i - 150)
        return Array(l[lo..<min(l.count, lo + 300)])
    }
}
