import SwiftUI

/// Pełny ekran: panel (OK), szybka lista kanałów (▲▼), menu akcji (⏯ lub przytrzymanie OK), Menu – wyjście.
/// Cały pilot jest obsługiwany przez jeden niewidoczny przycisk, żeby przypadkowe muśnięcie gładzika
/// nie przełączało kanałów (kanał zmienia się dopiero po wybraniu z listy).
struct FullscreenOverlay: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @EnvironmentObject var store: Store
    @State private var osd = true
    @State private var osdAt = Date()
    @State private var zapper = false
    @State private var actions = false
    @State private var audio = false
    @State private var subs = false
    @FocusState private var focus: FF?
    enum FF: Hashable { case catcher, ch(Int) }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Button { if !zapper { toggleOSD() } } label: { Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(InvisibleButtonStyle())
                .focused($focus, equals: .catcher)
                .onMoveCommand { d in move(d) }
                .onPlayPauseCommand { if p.kind == .vod { p.togglePause(); showOSD() } else { actions = true } }
                .onExitCommand { exit() }
                .contextMenu { actionButtons }

            if st.stalled {
                VStack(spacing: 16) { ProgressView(); Text("Buforowanie…").font(.system(size: 24)) }
                    .padding(34).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !p.notice.isEmpty {
                Text(p.notice).font(.system(size: 24, weight: .semibold)).padding(.horizontal, 30).padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 60)
            }
            if osd && !zapper { OSDPanel().transition(.opacity).allowsHitTesting(false) }
            if zapper { zapperPanel.transition(.move(edge: .leading)) }
        }
        .onExitCommand { exit() }
        .onAppear { focus = .catcher; showOSD() }
        .onChange(of: p.channel?.id) { _ in showOSD() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if osd && Date().timeIntervalSince(osdAt) > 6 && !actions { withAnimation { osd = false } }
            }
        }
        .confirmationDialog(p.title, isPresented: $actions, titleVisibility: .visible) { actionButtons; Button("Anuluj", role: .cancel) {} }
        .confirmationDialog("Ścieżka dźwięku", isPresented: $audio) {
            ForEach(p.audioTracks, id: \.0) { t in Button(t.1) { p.setAudio(t.0) } }
            Button("Anuluj", role: .cancel) {}
        }
        .confirmationDialog("Napisy", isPresented: $subs) {
            ForEach(p.subTracks, id: \.0) { t in Button(t.1) { p.setSub(t.0) } }
            Button("Anuluj", role: .cancel) {}
        }
    }

    @ViewBuilder private var actionButtons: some View {
        if p.kind == .live, let ch = p.channel {
            Button("Lista kanałów") { openZapper() }
            if !p.alts.isEmpty { Button("⇄ Zapasowe źródło (\(p.alts.count))") { p.switchAlt() } }
            Button(store.isFav("live", String(ch.id)) ? "Usuń z ulubionych" : "♥ Dodaj do ulubionych") { store.toggleFav("live", String(ch.id)) }
        } else {
            Button(p.paused ? "▶ Odtwarzaj" : "⏸ Pauza") { p.togglePause() }
        }
        Button("Ścieżka dźwięku…") { audio = true }
        Button("Napisy…") { subs = true }
        Button(p.kind == .live ? "Wyjdź z pełnego ekranu" : "Zakończ odtwarzanie") { leave() }
    }

    private func move(_ d: MoveCommandDirection) {
        if p.kind == .live {
            if d == .up || d == .down { openZapper() } else { showOSD() }
        } else {
            switch d {
            case .left: p.seek(-10)
            case .right: p.seek(30)
            default: break
            }
            showOSD()
        }
    }

    private func toggleOSD() { if osd { withAnimation { osd = false } } else { showOSD() } }
    private func showOSD() { osdAt = Date(); withAnimation { osd = true } }

    private func exit() {
        if zapper { closeZapper(); return }
        leave()
    }
    private func leave() {
        if p.kind == .live { p.fullscreen = false } else { p.stop() }
    }

    // MARK: szybka lista kanałów (jak „Quick Zapper” w Windows)
    private func openZapper() {
        guard p.kind == .live else { return }
        withAnimation(.easeOut(duration: 0.2)) { zapper = true }
        let id = p.channel?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if let id = id { focus = .ch(id) } }
    }
    private func closeZapper() {
        withAnimation(.easeOut(duration: 0.2)) { zapper = false }
        focus = .catcher
    }

    /// przy bardzo długich listach pokazujemy 600 kanałów wokół bieżącego (szybkie otwieranie panelu)
    private var zapItems: [(Int, Channel)] {
        let l = p.list
        guard l.count > 800 else { return Array(l.enumerated()).map { ($0.offset, $0.element) } }
        let i = p.channel.flatMap { c in l.firstIndex(of: c) } ?? 0
        let lo = max(0, i - 300), hi = min(l.count, lo + 600)
        return (lo..<hi).map { ($0, l[$0]) }
    }

    private var zapperPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Kanały").font(.system(size: 30, weight: .heavy)).padding(.leading, 10)
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(zapItems, id: \.1.id) { i, ch in
                            Button {
                                closeZapper()
                                if ch.id != p.channel?.id { p.playLive(ch, in: p.list) }
                            } label: {
                                HStack(spacing: 16) {
                                    Text("\(i + 1)").font(.system(size: 20)).foregroundStyle(T.muted).monospacedDigit().frame(width: 50, alignment: .trailing)
                                    Logo(url: ch.icon, name: ch.name).frame(width: 70, height: 46)
                                    Text(ch.name).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if ch.id == p.channel?.id { Image(systemName: "play.fill").foregroundStyle(T.fireEnd) }
                                }
                            }
                            .buttonStyle(CardStyle(selected: ch.id == p.channel?.id, radius: 12, padH: 12, padV: 8, fireWhenSelected: false))
                            .focused($focus, equals: .ch(ch.id))
                            .id(ch.id)
                        }
                    }
                    .padding(14)
                }
                .onAppear { if let id = p.channel?.id { sv.scrollTo(id, anchor: .center) } }
            }
        }
        .padding(.top, 50).padding(.horizontal, 30)
        .frame(width: 640)
        .frame(maxHeight: .infinity)
        .background(LinearGradient(colors: [Color.black.opacity(0.92), Color.black.opacity(0.75)], startPoint: .leading, endPoint: .trailing))
        .onExitCommand { closeZapper() }
    }
}

/// Dolny panel informacji (bez elementów do wybierania – nie zabiera pilota).
struct OSDPanel: View {
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            HStack(alignment: .center, spacing: 16) {
                if p.kind == .live { Badge("NA ŻYWO", fire: true) }
                Text(p.title).font(.system(size: 40, weight: .heavy)).lineLimit(1)
                Spacer()
                if st.videoSize.height > 0 { Badge(resLabel(st.videoSize)) }
                if p.kind == .live { Badge("zapas \(st.cushion.s1) s"); if !p.engineName.isEmpty { Badge(p.engineName) } }
            }
            if p.kind == .live {
                if let now = p.epg.first {
                    let prog = max(0, min(1, Date().timeIntervalSince(now.start) / max(1, now.end.timeIntervalSince(now.start))))
                    HStack { Text("Teraz: \(now.title)").font(.system(size: 26, weight: .semibold)).lineLimit(1); Spacer(); Text("\(hm(now.start)) – \(hm(now.end))").foregroundStyle(T.text2) }
                    ProgressView(value: prog).tint(T.fireEnd)
                    if p.epg.count > 1 { Text("Później: \(hm(p.epg[1].start))  \(p.epg[1].title)").foregroundStyle(T.text2).lineLimit(1) }
                }
                Text("▲▼ lista kanałów · OK – panel · ⏯ lub przytrzymaj OK – opcje · Menu – wyjście").font(.system(size: 20)).foregroundStyle(T.text2)
            } else {
                ProgressView(value: st.duration > 0 ? min(1, st.position / st.duration) : 0).tint(T.fireEnd)
                HStack { Text(ts(st.position)); Spacer(); Text(ts(st.duration)) }.font(.system(size: 22)).foregroundStyle(T.text2).monospacedDigit()
                Text("◀ 10 s · ▶ 30 s · ⏯ pauza · przytrzymaj OK – dźwięk i napisy · Menu – wyjście").font(.system(size: 20)).foregroundStyle(T.text2)
            }
        }
        .padding(.horizontal, 80).padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom))
    }
    private func ts(_ s: Double) -> String {
        let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
