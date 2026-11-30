import SwiftUI

/// Pełny ekran: szklane kapsuły u góry, dolny dock z akcjami i poziomy Quick Zapper.
/// Ukryty panel: OK – pokazuje panel, ▲▼ – od razu Quick Zapper, ◀▶ – przewijanie filmu.
/// Menu: najpierw chowa Zapper/panel, dopiero potem zamyka odtwarzacz.
struct FullscreenOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store
    @State private var osd = false
    @State private var zapper = false
    @State private var touched = Date()
    @State private var audio = false
    @State private var subs = false
    @State private var epgSheet = false
    @FocusState private var focus: FF?
    enum FF: Hashable { case catcher, btn(String), ch(Int) }

    var body: some View {
        ZStack {
            Button { if EventsModel.shared.due != nil { EventsModel.shared.switchToDue() } else { show(zap: false) } } label: { Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(InvisibleButtonStyle())
                .focused($focus, equals: .catcher)
                .disabled(osd)
                .onMoveCommand { d in
                    if p.kind == .live { if d == .up || d == .down { show(zap: true) } else { show(zap: false) } }
                    else { if d == .left { p.seek(-10) } else if d == .right { p.seek(30) }; show(zap: false) }
                }

            if p.kind == .vod { SubtitleLayer(raised: osd) }
            if st.stalled { ProgressView().scaleEffect(1.6) }
            if !p.notice.isEmpty {
                Text(p.notice).font(.system(size: 24, weight: .medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 30).padding(.vertical, 14).wujaGlassCapsule()
                    .frame(maxWidth: 1300).frame(maxHeight: .infinity, alignment: .top).padding(.top, osd ? 150 : W.marginV)
            }
            if osd {
                VStack(spacing: 20) {
                    topPills
                    Spacer()
                    dock
                    if zapper && p.kind == .live { zapperRow }
                }
                .padding(.horizontal, W.marginH - 20).padding(.vertical, W.marginV)
                .transition(.opacity)
            }
        }
        .onPlayPauseCommand { p.togglePause(); show(zap: false) }
        .onExitCommand {
            if zapper { withAnimation(W.spring) { zapper = false }; focus = .btn("main"); touched = Date() }
            else if osd { hide() }
            else if p.kind == .live { p.fullscreen = false } else { p.stop() }
        }
        .onAppear { focus = .catcher; show(zap: false) }
        .onChange(of: focus) { _ in touched = Date() }
        .onChange(of: p.channel?.id) { _ in touched = Date() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if osd && Date().timeIntervalSince(touched) > (zapper ? 8 : 4) && !audio && !subs && !epgSheet && !p.paused { hide() }
            }
        }
        .confirmationDialog("Ścieżka dźwięku", isPresented: $audio) {
            ForEach(p.audioTracks, id: \.0) { t in Button(t.1) { p.setAudio(t.0) } }
            if p.audioTracks.isEmpty { Button("Ten kanał ma jedną ścieżkę dźwięku") {} }
            Button("Anuluj", role: .cancel) {}
        }
        .confirmationDialog("Napisy", isPresented: $subs) {
            if p.kind == .vod {
                Button("Polskie napisy (dobierz automatycznie)") { p.polishSubs(force: true) }
                Button("Inne napisy (gdy te nie pasują)") { p.polishSubs(force: true, next: true) }
                Button("Napisy wcześniej o 0,5 s") { p.shiftSubs(-0.5) }
                Button("Napisy później o 0,5 s") { p.shiftSubs(0.5) }
                Button("Wyłącz napisy") { p.subsOff() }
            }
            ForEach(p.subTracks, id: \.0) { t in Button(t.1) { p.setSub(t.0) } }
            if p.subTracks.isEmpty && p.kind != .vod { Button("Brak napisów w tym strumieniu") {} }
            Button("Anuluj", role: .cancel) {}
        }
        .sheet(isPresented: $epgSheet) { epgList }
    }

    private func show(zap: Bool) {
        touched = Date()
        withAnimation(W.spring) { osd = true; zapper = zap && p.kind == .live }
        let target: FF = zap && p.kind == .live ? (p.channel.map { .ch($0.id) } ?? .btn("main")) : .btn("main")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { focus = target }
    }
    private func hide() {
        withAnimation(.easeOut(duration: 0.25)) { osd = false; zapper = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focus = .catcher }
    }

    // MARK: górne kapsuły
    private var topPills: some View {
        HStack {
            HStack(spacing: 14) {
                Image("Logo").resizable().scaledToFit().frame(width: 44, height: 44)
                if p.kind == .live, let ch = p.channel {
                    let n = (p.list.firstIndex(of: ch) ?? 0) + 1
                    Text("\(n) · \(ch.name)").font(.system(size: 28, weight: .semibold)).monospacedDigit().lineLimit(1)
                    Circle().fill(W.accentRuby).frame(width: 12, height: 12)
                    Text("NA ŻYWO").font(.system(size: 24, weight: .semibold)).foregroundStyle(W.accentRubyLight)
                } else {
                    Text(p.title).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 14).wujaGlassCapsule()
            Spacer()
            HStack(spacing: 20) {
                if !st.streamLabel.isEmpty { Text(st.streamLabel) }
                if p.kind == .live { Text("zapas \(st.cushion.s1) s").foregroundStyle(W.textSecondary) }
                TimelineView(.periodic(from: .now, by: 20)) { c in Text(hm(c.date)) }
            }
            .font(.system(size: 26, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 24).padding(.vertical, 14).wujaGlassCapsule()
        }
    }

    // MARK: dolny dock
    private var dock: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    if p.kind == .live {
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(p.epg.first?.title ?? p.title).font(.system(size: 40, weight: .bold)).lineLimit(1)
                            if let e = p.epg.first { Text("\(hm(e.start)) – \(hm(e.end))").font(.system(size: 28)).monospacedDigit().foregroundStyle(W.textSecondary) }
                        }
                        if p.epg.count > 1 { Text("Następnie: \(p.epg[1].title) (\(hm(p.epg[1].start)))").font(.system(size: 24)).foregroundStyle(W.textSecondary).lineLimit(1) }
                    } else {
                        Text(p.title).font(.system(size: 40, weight: .bold)).lineLimit(1)
                    }
                }
                Spacer(minLength: 20)
                HStack(spacing: 18) {
                    if p.kind == .live, let ch = p.channel {
                        cbtn("main", "square.grid.3x1.below.line.grid.1x2") { show(zap: true) }
                        cbtn("fav", store.isFav("live", String(ch.id)) ? "heart.fill" : "heart") { store.toggleFav("live", String(ch.id)) }
                        if !p.alts.isEmpty { cbtn("alt", "arrow.left.arrow.right") { p.switchAlt() } }
                        cbtn("epg", "list.bullet.rectangle") { epgSheet = true }
                    } else {
                        cbtn("back", "gobackward.10") { p.seek(-10) }
                        cbtn("main", p.paused ? "play.fill" : "pause.fill") { p.togglePause() }
                        cbtn("fwd", "goforward.30") { p.seek(30) }
                    }
                    cbtn("audio", "speaker.wave.2") { audio = true }
                    cbtn("subs", "captions.bubble") { subs = true }
                }
                .focusSection()
            }
            HStack(spacing: 18) {
                if p.kind == .live {
                    let e = p.epg.first
                    let v = e.map { Date().timeIntervalSince($0.start) / max(1, $0.end.timeIntervalSince($0.start)) } ?? 1
                    if p.paused { Image(systemName: "pause.fill").font(.system(size: 26)) }
                    bar(v, live: true)
                } else {
                    Text(ts(st.position)).monospacedDigit()
                    bar(st.duration > 0 ? st.position / st.duration : 0, live: false)
                    Text(ts(st.duration)).monospacedDigit().foregroundStyle(W.textSecondary)
                }
            }
            .font(.system(size: 24, weight: .medium))
        }
        .padding(.horizontal, 36).padding(.vertical, 26)
        .wujaGlass(cornerRadius: 34)
    }

    private func cbtn(_ id: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button { touched = Date(); action() } label: { Image(systemName: icon) }
            .buttonStyle(CircleStyle())
            .focused($focus, equals: .btn(id))
    }

    private func bar(_ v: Double, live: Bool) -> some View {
        GeometryReader { g in
            let x = g.size.width * CGFloat(max(0, min(1, v)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(height: 6)
                Capsule().fill(Color.white).frame(width: x, height: 6)
                Circle().fill(live ? W.accentRuby : Color.white).frame(width: 18, height: 18).offset(x: max(0, x - 9))
            }
            .frame(height: 18)
        }
        .frame(height: 18)
    }

    // MARK: Quick Zapper – poziomy pas sąsiednich kanałów
    private var zapItems: [(Int, Channel)] {
        let l = p.list
        guard l.count > 400 else { return Array(l.enumerated()).map { ($0.offset, $0.element) } }
        let i = p.channel.flatMap { c in l.firstIndex(of: c) } ?? 0
        let lo = max(0, i - 150), hi = min(l.count, lo + 300)
        return (lo..<hi).map { ($0, l[$0]) }
    }

    private var zapperRow: some View {
        ScrollViewReader { sv in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 18) {
                    ForEach(zapItems, id: \.1.id) { i, ch in
                        Button {
                            touched = Date()
                            if ch.id != p.channel?.id { p.playLive(ch, in: p.list) } else { hide() }
                        } label: {
                            VStack(spacing: 8) {
                                Logo(url: ch.icon, name: ch.name).frame(width: 120, height: 70)
                                Text("\(i + 1) · \(ch.name)").font(.system(size: 22, weight: .semibold)).monospacedDigit().lineLimit(1)
                            }
                            .frame(width: 300)
                        }
                        .buttonStyle(CardStyle(selected: ch.id == p.channel?.id, radius: 22, padH: 14, padV: 16, scale: 1.05))
                        .focused($focus, equals: .ch(ch.id))
                        .id(ch.id)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 22)
            }
            .scrollClipDisabled()
            .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
        }
        .frame(height: 190)
        .wujaGlass(cornerRadius: 34)
        .focusSection()
        .transition(.move(edge: .bottom).combined(with: .opacity))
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

    private func ts(_ s: Double) -> String {
        let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Napisy rysowane przez aplikację (pobrane z internetu i dopasowane do filmu); wygląd wg ustawień.
struct SubtitleLayer: View {
    @ObservedObject var d = SubsDisplay.shared
    @EnvironmentObject var store: Store
    let raised: Bool
    var body: some View {
        if !d.line.isEmpty { SubtitleText(text: d.line, s: store.settings).padding(.bottom, raised ? 360 : (store.settings.subPos == 1 ? 170 : 70)).allowsHitTesting(false) }
    }
}

struct SubtitleText: View {
    let text: String
    let s: AppSettings
    var body: some View {
        let size: CGFloat = [36, 46, 58, 70][min(max(s.subSize, 0), 3)]
        let outline = s.subBg == 0
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(s.subColor == 1 ? Color(hex: "#FFE14D") : Color.white)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 1, x: 0, y: 0)
            .shadow(color: .black.opacity(outline ? 1 : 0), radius: 3, x: 0, y: 2)
            .shadow(color: .black.opacity(outline ? 0.9 : 0), radius: 8, x: 0, y: 0)
            .padding(.horizontal, outline ? 0 : 22).padding(.vertical, outline ? 0 : 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(s.subBg == 2 ? 1 : (s.subBg == 1 ? 0.55 : 0))))
            .padding(.horizontal, 160)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
