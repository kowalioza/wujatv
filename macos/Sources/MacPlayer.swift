import SwiftUI
import AppKit

/// Nakładka odtwarzacza na pełnym ekranie: sterowanie na delikatnych gradientach, pokazuje się po ruchu myszy i znika po 3 s.
/// Kanały: dolny pasek, lista kanałów (L), opcje kanału (O), program (P). Filmy i seriale: pasek z przewijaniem i opcje.
struct MacPlayerOverlay: View {
    @EnvironmentObject var store: Store
    @ObservedObject var p = PlayerModel.shared
    // PlayerStats (pozycja filmu, zapas) czytają tylko małe widoki MacStatsLine i MacVodTimeline –
    // nakładka nie przelicza się kilka razy na sekundę, a gdy jest ukryta, nic z niej nie pracuje
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var subs = SubsDisplay.shared
    @Environment(\.accessibilityReduceMotion) private var reduce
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
            if barOn {
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color.black.opacity(0.72), Color.black.opacity(0.0)], startPoint: .top, endPoint: .bottom).frame(height: 180)
                    Spacer(minLength: 0)
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Color.black.opacity(0.55), location: 0.45), .init(color: Color.black.opacity(0.88), location: 1)],
                                   startPoint: .top, endPoint: .bottom).frame(height: 360)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            MacPlayerStatus(compact: false).allowsHitTesting(false)
            if !live && !subs.line.isEmpty { subtitle.allowsHitTesting(false) }
            if barOn {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    if live { liveBar } else { vodBar }
                }
                .padding(.horizontal, 44).padding(.top, 30).padding(.bottom, 32)
                .transition(.opacity)
            }
            panels
        }
        .onContinuousHover { _ in ui.poke() }
        .animation(reduce ? nil : .easeOut(duration: 0.2), value: barOn)
        .animation(reduce ? nil : .easeOut(duration: 0.22), value: ui.panel)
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
            .padding(.bottom, barOn ? 230 : (s.subPos == 1 ? 110 : 50))
    }


    // MARK: góra
    private var topBar: some View {
        HStack(spacing: 14) {
            Button { ui.leaveFull() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(MIconButton(size: 42, onVideo: true))
                .help(live && ui.section == .live ? "Wróć do listy (Esc)" : (live ? "Zamknij pełny ekran (Esc)" : "Zamknij (Esc)"))
            if live, let c = p.zapPreview ?? p.channel {
                Logo(url: c.icon, name: c.name, inset: 0.1, radius: 8).frame(width: 92, height: 52).id(c.id)
            } else if !live {
                Text(showName).font(.system(size: 15, weight: .semibold)).foregroundStyle(M.text.opacity(0.9)).lineLimit(1)
            }
            Spacer()
            if live {
                HStack(spacing: 8) {
                    Circle().fill(p.paused || p.timeshift ? M.text3 : M.live).frame(width: 7, height: 7)
                    Text(p.paused ? "Pauza" : (p.timeshift ? "Z opóźnieniem" : "Na żywo")).font(.system(size: 12, weight: .semibold))
                    MacStatsLine(style: .cushion).font(.system(size: 12)).foregroundStyle(M.text2)
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.38)))
                if let ch = p.channel {
                    let fav = store.isFav("live", String(ch.id))
                    Button { store.toggleFav("live", String(ch.id)) } label: { Image(systemName: fav ? "heart.fill" : "heart") }
                        .buttonStyle(MIconButton(size: 42, onVideo: true, tint: fav ? M.gold : nil))
                        .help(fav ? "Usuń z ulubionych" : "Dodaj do ulubionych")
                }
            }
            Button { ui.panel = ui.panel == .keys ? .none : .keys } label: { Image(systemName: "keyboard") }
                .buttonStyle(MIconButton(size: 42, onVideo: true, tint: ui.panel == .keys ? M.goldHi : nil))
                .help("Skróty klawiszowe (H)")
        }
    }

    // MARK: dolny pasek – kanał
    private var liveBar: some View {
        let ch = p.zapPreview ?? p.channel
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if p.zapPreview == nil {
                    MLiveBadge(text: p.paused ? "PAUZA" : (p.timeshift ? "Z OPÓŹNIENIEM" : "NA ŻYWO"), red: !p.paused && !p.timeshift)
                }
                Text(ch?.name ?? p.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(M.text).lineLimit(1)
                if p.zapPreview == nil, let e = p.epg.first {
                    Text("·").foregroundStyle(M.text3)
                    Text("\(hm(e.start)) – \(hm(e.end))").font(.system(size: 14)).monospacedDigit().foregroundStyle(M.text2)
                }
                MacStatsLine(style: .info).font(.system(size: 12)).foregroundStyle(M.text3).lineLimit(1).padding(.leading, 4)
            }
            Text(liveTitle).font(.system(size: 36, weight: .bold)).tracking(-0.6).foregroundStyle(M.text).lineLimit(1).minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            if let next = liveNext {
                Text(next).font(.system(size: 13)).foregroundStyle(M.text2).lineLimit(1)
            }
            if p.zapPreview == nil, let e = p.epg.first {
                HStack(spacing: 14) {
                    Text(hm(e.start)).monospacedDigit()
                    MTimeProgress(start: e.start, end: e.end, height: 4)
                    Text(hm(e.end)).monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(M.text2)
                .padding(.top, 4)
            }
            HStack(spacing: 12) {
                Button { p.togglePause() } label: { Image(systemName: p.paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(MIconButton(size: 54, gold: true)).help("Pauza (spacja)")
                Button { p.zap(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(MIconButton(size: 42, onVideo: true)).help("Poprzedni kanał na liście (↑)")
                Button { p.zap(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(MIconButton(size: 42, onVideo: true)).help("Następny kanał na liście (↓)")
                if p.timeshift {
                    Button { p.backToLive() } label: { Label("Na żywo", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(MGlass()).help("Wróć do nadawania na żywo")
                }
                volume.padding(.leading, 6)
                Spacer(minLength: 12)
                Button { ui.panel = ui.panel == .list ? .none : .list } label: { Label("Lista kanałów", systemImage: "list.bullet") }
                    .buttonStyle(MGlass(selected: ui.panel == .list)).help("Lista kanałów (L)")
                Button { ui.panel = ui.panel == .epg ? .none : .epg } label: { Label("Program", systemImage: "calendar") }
                    .buttonStyle(MGlass(selected: ui.panel == .epg)).help("Program kanału (P)")
                Button { ui.panel = ui.panel == .options ? .none : .options } label: { Label("Opcje", systemImage: "slider.horizontal.3") }
                    .buttonStyle(MGlass(selected: ui.panel == .options)).help("Opcje kanału (O)")
                Button { ui.toggleFull() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .buttonStyle(MIconButton(size: 42, onVideo: true)).help("Pełny ekran (F)")
            }
            .padding(.top, 6)
        }
    }
    /// duży tytuł: trwająca audycja (przy przełączaniu – audycja na kanale docelowym)
    private var liveTitle: String {
        if p.zapPreview != nil { return p.zapEpg?.title ?? "Przełączam…" }
        if let e = p.epg.first { return e.title }
        return p.channel?.name ?? p.title
    }
    /// druga linia: następna audycja albo stan programu
    private var liveNext: String? {
        if p.zapPreview != nil { return nil }
        if p.epg.isEmpty { return p.epgLoaded ? "Brak informacji o programie" : "Wczytuję program…" }
        if p.epg.count > 1 { return "Potem \(hm(p.epg[1].start)) · \(p.epg[1].title)" }
        return nil
    }
    private var volume: some View {
        HStack(spacing: 8) {
            Image(systemName: ui.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 13)).foregroundStyle(M.text).frame(width: 18)
            Slider(value: Binding(get: { ui.volume }, set: { ui.setVolume($0) }), in: 0...1).frame(width: 110).controlSize(.small).tint(M.gold)
        }
        .help("Głośność (kółko myszy)")
    }

    // MARK: dolny pasek – film / odcinek
    private var vodBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let se = p.vodSeasonEp {
                    Text("Sezon \(se.0) · Odcinek \(se.1)").font(.system(size: 14, weight: .semibold)).foregroundStyle(M.goldHi)
                }
                MacStatsLine(style: .vodInfo).font(.system(size: 12)).foregroundStyle(M.text3).lineLimit(1)
            }
            Text(showName).font(.system(size: 36, weight: .bold)).tracking(-0.6).foregroundStyle(M.text).lineLimit(1).minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            MacVodTimeline(seekTo: $seekTo)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(M.text2)
            .padding(.top, 4)
            HStack(spacing: 12) {
                Button { p.togglePause() } label: { Image(systemName: p.paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(MIconButton(size: 54, gold: true)).help("Pauza (spacja)")
                Button { p.seek(-10) } label: { Image(systemName: "gobackward.10") }.buttonStyle(MIconButton(size: 42, onVideo: true)).help("10 s wstecz (←)")
                Button { p.seek(30) } label: { Image(systemName: "goforward.30") }.buttonStyle(MIconButton(size: 42, onVideo: true)).help("30 s naprzód (→)")
                volume.padding(.leading, 6)
                Spacer(minLength: 12)
                if let n = p.nextEpisode {
                    Button { p.playEpisode(n) } label: { Label("Następny odcinek", systemImage: "forward.end.fill") }.buttonStyle(MGlass())
                }
                Button { ui.panel = ui.panel == .options ? .none : .options } label: { Label("Dźwięk i napisy", systemImage: "captions.bubble") }
                    .buttonStyle(MGlass(selected: ui.panel == .options)).help("Dźwięk i napisy (O)")
                Button { ui.toggleFull() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(MIconButton(size: 42, onVideo: true)).help("Pełny ekran (F)")
            }
            .padding(.top, 6)
        }
    }
    private var showName: String {
        let name = p.vodShowName.isEmpty ? p.title : p.vodShowName
        let t = cleanTitle(name).title
        return t.isEmpty ? name : t
    }

    // MARK: panele (wysuwane z prawej krawędzi)
    @ViewBuilder private var panels: some View {
        switch ui.panel {
        case .none: EmptyView()
        case .options:
            side(live ? "Opcje kanału" : "Dźwięk i napisy", 380) { if live { liveOptions } else { vodOptions } }
        case .list:
            side("Lista kanałów", 400) { MacOverlayList() }
        case .epg:
            side("Program", 420) { epgPanel }
        case .keys:
            side("Skróty klawiszowe", 380) { keysPanel }
        }
    }

    private func side<C: View>(_ title: String, _ w: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 20, weight: .semibold)).foregroundStyle(M.text)
                Spacer()
                Button { ui.panel = .none } label: { Image(systemName: "xmark") }.buttonStyle(MIconButton(size: 34)).help("Zamknij (Esc)")
            }
            .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) { content() }
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 16)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: w)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(hex: "#111217").opacity(0.95))
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1) }
        .shadow(color: .black.opacity(0.4), radius: 30, x: -10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    private func opt(_ t: String, _ d: String, _ v: String, icon: String, _ action: @escaping () -> Void) -> some View {
        Button { ui.poke(); action() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(M.text2).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(M.text)
                    Text(d).font(.system(size: 11.5)).foregroundStyle(M.text3).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(v).font(.system(size: 12, weight: .semibold)).foregroundStyle(M.goldHi).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .buttonStyle(MRow(radius: 10))
    }

    private var liveOptions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if p.timeshift { opt("Wróć do nadawania", "oglądasz z opóźnieniem po pauzie", "włącz", icon: "dot.radiowaves.left.and.right") { p.backToLive(); ui.panel = .none } }
                opt("Poprzedni kanał", "wróć do ostatnio oglądanego (Backspace)", "włącz", icon: "arrow.uturn.backward") { p.prevChannel(); ui.panel = .none }
                opt("Zaznacz przycięcie", "zapisuje tę chwilę w raporcie (M)", "zaznacz", icon: "exclamationmark.bubble") { p.markGlitch(); ui.panel = .none }
                opt("Źródło", p.alts.isEmpty ? "ten kanał ma jedno źródło" : "zapasowych: \(p.alts.count), także z innego konta", p.alts.isEmpty ? "–" : "zmień", icon: "arrow.triangle.branch") { p.switchAlt() }
                trackMenu("Dźwięk", "ścieżki dźwięku tego kanału", p.audioTracks, empty: "Jedna ścieżka dźwięku", icon: "waveform") { p.setAudio($0) }
                trackMenu("Napisy", "napisy nadawane z kanałem", p.subTracks, empty: "Brak napisów w tym strumieniu", icon: "captions.bubble") { p.setSub($0) }
                if let ch = p.channel {
                    opt("Ulubione", "kanał na liście ulubionych", store.isFav("live", String(ch.id)) ? "tak" : "nie", icon: "heart") { store.toggleFav("live", String(ch.id)) }
                }
                opt("Opóźnienie", "działa od następnego włączenia kanału", store.settings.latency == .low ? "minimalne" : store.settings.latency == .balanced ? "zrównoważone" : "stabilne", icon: "timer") {
                    let all = LatencyMode.allCases
                    store.settings.latency = all[((all.firstIndex(of: store.settings.latency) ?? 0) + 1) % all.count]
                }
                opt("Odtwarzacz", "dla tego kanału: Apple albo VLC", p.engineChoice == "apple" ? "Apple" : p.engineChoice == "vlc" ? "VLC" : "auto", icon: "play.rectangle") { p.cycleEngine() }
                MacStatsLine(style: .options).font(.system(size: 11)).foregroundStyle(M.text3).padding(.horizontal, 12).padding(.top, 12)
            }
        }
    }

    private func trackMenu(_ t: String, _ d: String, _ tracks: [(Int32, String)], empty: String, icon: String, _ pick: @escaping (Int32) -> Void) -> some View {
        Menu {
            if tracks.isEmpty { Text(empty) }
            ForEach(tracks, id: \.0) { tr in Button(tr.1) { pick(tr.0) } }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(M.text2).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(M.text)
                    Text(d).font(.system(size: 11.5)).foregroundStyle(M.text3).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(tracks.isEmpty ? "–" : "\(tracks.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(M.goldHi)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(M.text3)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private static let rates: [Float] = [0.75, 1, 1.25, 1.5]
    private var vodOptions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                trackMenu("Ścieżka dźwięku", p.audioName.isEmpty ? "ścieżki w pliku" : p.audioName, p.audioTracks, empty: "Jedna ścieżka w pliku", icon: "waveform") { p.setAudio($0) }
                opt("Polskie napisy", "dobierz automatycznie z OpenSubtitles", "pobierz", icon: "captions.bubble") { p.polishSubs(force: true) }
                opt("Inne napisy", "gdy pobrane nie pasują do filmu", "następne", icon: "arrow.triangle.2.circlepath") { p.polishSubs(force: true, next: true) }
                trackMenu("Napisy z pliku", p.subName.isEmpty ? "wbudowane w plik" : p.subName, p.subTracks.filter { $0.0 >= 0 }, empty: "Brak napisów w pliku", icon: "text.bubble") { p.setSub($0) }
                opt("Wyłącz napisy", p.subsInfo.isEmpty ? "–" : p.subsInfo, "wyłącz", icon: "xmark.circle") { p.subsOff() }
                opt("Napisy wcześniej", "przesunięcie co 0,5 s", shiftText, icon: "backward") { p.shiftSubs(-0.5) }
                opt("Napisy później", "przesunięcie co 0,5 s", shiftText, icon: "forward") { p.shiftSubs(0.5) }
                opt("Wielkość napisów", "napisy pobrane przez aplikację", AppSettings.subSizes[min(max(store.settings.subSize, 0), 3)], icon: "textformat.size") { store.settings.subSize = (store.settings.subSize + 1) % 4 }
                opt("Tło napisów", "napisy pobrane przez aplikację", AppSettings.subBgs[min(max(store.settings.subBg, 0), 2)], icon: "rectangle.fill") { store.settings.subBg = (store.settings.subBg + 1) % 3 }
                opt("Szybkość", "kolejne kliknięcia zmieniają", rateLabel(p.rate), icon: "speedometer") {
                    let r = Self.rates
                    p.setRate(r[((r.firstIndex(of: p.rate) ?? 1) + 1) % r.count])
                }
                if p.vodSeasonEp != nil {
                    opt("Następny odcinek", "włącza się sam po zakończeniu odcinka", store.settings.autoNext ? "tak" : "nie", icon: "forward.end") { store.settings.autoNext.toggle() }
                }
            }
        }
    }
    private var shiftText: String { String(format: "%+.1f s", p.subShiftNow).replacingOccurrences(of: ".", with: ",") }

    private var epgPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(p.title).font(.system(size: 13, weight: .medium)).foregroundStyle(M.text2).lineLimit(1).padding(.horizontal, 12).padding(.bottom, 6)
            if p.epg.isEmpty { Text("Brak programu TV dla tego kanału").font(MFont.meta).foregroundStyle(M.text3).padding(.horizontal, 12) }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(p.epg.enumerated()), id: \.offset) { i, e in
                        let on = i == 0
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("\(hm(e.start))–\(hm(e.end))").font(.system(size: 12, weight: on ? .semibold : .regular)).monospacedDigit()
                                .foregroundStyle(on ? M.goldHi : M.text3).frame(width: 88, alignment: .leading)
                            Text(e.title).font(.system(size: 13.5, weight: on ? .semibold : .regular)).foregroundStyle(on ? M.text : Color(hex: "#D0D0D6")).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? M.goldTint : Color.clear))
                    }
                }
            }
        }
    }

    private var keysPanel: some View {
        let keys: [(String, String)] = [("Pełny ekran", "F lub dwuklik"), ("Pauza", "Spacja"), ("Kanał w górę / w dół", "↑ / ↓"), ("Poprzedni kanał", "Backspace"),
                                        ("Lista kanałów", "L"), ("Opcje", "O"), ("Program kanału", "P"), ("Zaznacz przycięcie", "M"),
                                        ("Film: przewijanie", "← / →"), ("Film: głośność", "↑ / ↓"), ("Głośność", "kółko myszy"), ("Ta lista", "H lub ?"), ("Zamknij / wróć", "Esc")]
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(keys, id: \.0) { k in
                HStack {
                    Text(k.0).font(.system(size: 13.5)).foregroundStyle(Color(hex: "#D6D6DC"))
                    Spacer()
                    Text(k.1).font(.system(size: 12, weight: .semibold)).foregroundStyle(M.text)
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
    }
}

/// Lista kanałów na obrazie (L): bieżąca lista, klik przełącza kanał.
struct MacOverlayList: View {
    @ObservedObject var p = PlayerModel.shared
    var body: some View {
        let l = window(p.list)
        ScrollViewReader { sv in
            ScrollView {
                LazyVStack(spacing: 2) {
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

// MARK: - Małe widoki z danymi odtwarzacza (oszczędność procesora)
// PlayerStats zmienia się kilka razy na sekundę (pozycja filmu, zapas). Gdy czytał go cały ekran,
// SwiftUI przeliczał przy każdej zmianie całą nakładkę albo listę kanałów. Teraz przeliczają się tylko te wiersze.

/// Wiersz parametrów strumienia w wybranym formacie – te same teksty co wcześniej.
struct MacStatsLine: View {
    enum Style { case live, label, cushion, info, vodInfo, options }
    let style: Style
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    var body: some View { Text(text) }

    private var info: String {
        var a: [String] = []
        if !st.streamLabel.isEmpty { a.append(st.streamLabel) }
        if !p.engineName.isEmpty { a.append(p.engineName) }
        if p.kind == .live { a.append(p.alts.isEmpty ? "jedno źródło" : "źródeł zapasowych: \(p.alts.count)") }
        return a.joined(separator: " · ")
    }
    private var text: String {
        switch style {
        case .live:
            var a: [String] = []
            if !st.streamLabel.isEmpty { a.append(st.streamLabel) }
            a.append("zapas \(Int(st.cushion.rounded())) s")
            if !p.engineName.isEmpty { a.append(p.engineName) }
            a.append(p.alts.isEmpty ? "jedno źródło" : "źródeł zapasowych: \(p.alts.count)")
            return a.joined(separator: " · ")
        case .label: return st.streamLabel.isEmpty ? " " : st.streamLabel
        case .cushion: return "zapas \(Int(st.cushion.rounded())) s"
        case .info: return info
        case .vodInfo: return info + (p.subsInfo.isEmpty ? "" : " · napisy: \(p.subsInfo)")
        case .options: return info + " · zapas \(st.cushion.s1) s"
        }
    }
}

/// Pozycja filmu, suwak przewijania i długość (jedyny element nakładki VOD odświeżany w trakcie odtwarzania).
struct MacVodTimeline: View {
    @Binding var seekTo: Double?
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    var body: some View {
        let dur = max(st.duration, 1)
        HStack(spacing: 14) {
            Text(clock(seekTo ?? st.position)).monospacedDigit()
            Slider(value: Binding(get: { min(seekTo ?? st.position, dur) }, set: { seekTo = $0 }), in: 0...dur, onEditingChanged: { editing in
                if !editing, let t = seekTo { p.seek(t - st.position); seekTo = nil }
            })
            .controlSize(.small)
            .tint(M.gold)
            Text(clock(st.duration)).monospacedDigit()
        }
    }
}
