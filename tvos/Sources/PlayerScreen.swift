import SwiftUI

/// Przycisk bez wyglądu – łapie pilota, gdy panel odtwarzacza jest ukryty.
struct InvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct PlayerScreen: View {
    @ObservedObject var p = PlayerModel.shared
    @EnvironmentObject var store: Store
    @State private var osd = true
    @State private var osdAt = Date()
    @State private var tracks = false
    @FocusState private var focus: Field?
    enum Field: Hashable { case catcher, alt, fav, tracks, play }

    var body: some View {
        ZStack {
            VLCView().ignoresSafeArea()

            // łapacz pilota: góra/dół = zmiana kanału, lewo/prawo = przewijanie filmu, OK = panel
            Button { showOSD() } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(InvisibleButtonStyle())
                .focused($focus, equals: .catcher)
                .onMoveCommand { d in
                    switch d {
                    case .up: if p.kind == .live { p.zap(-1); showOSD() }
                    case .down: if p.kind == .live { p.zap(1); showOSD() }
                    case .left: if p.kind == .vod { p.seek(-10); showOSD() }
                    case .right: if p.kind == .vod { p.seek(30); showOSD() }
                    default: break
                    }
                }
                .ignoresSafeArea()

            if p.stalled {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Buforowanie…").font(.callout)
                }
                .padding(30).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            }

            if !p.notice.isEmpty {
                Text(p.notice).font(.callout).padding(.horizontal, 30).padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 60)
            }

            if osd { panel.transition(.opacity) }
        }
        .onPlayPauseCommand { p.togglePause(); showOSD() }
        .onExitCommand {
            if osd { osd = false; focus = .catcher } else { p.stop() }
        }
        .onAppear { focus = .catcher; showOSD() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if osd && Date().timeIntervalSince(osdAt) > 6 && !tracks { withAnimation { osd = false }; focus = .catcher }
            }
        }
        .confirmationDialog("Ścieżki", isPresented: $tracks) {
            ForEach(p.audioTracks, id: \.0) { t in Button("Dźwięk: \(t.1)") { p.setAudio(t.0) } }
            ForEach(p.subTracks, id: \.0) { t in Button("Napisy: \(t.1)") { p.setSub(t.0) } }
            Button("Anuluj", role: .cancel) {}
        }
    }

    private func showOSD() { osdAt = Date(); withAnimation { osd = true } }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                if p.kind == .live { Text("NA ŻYWO").font(.caption).bold().padding(.horizontal, 12).padding(.vertical, 4).background(accent, in: Capsule()) }
                Text(p.title).font(.title2).bold().lineLimit(1)
                Spacer()
                if p.videoSize.height > 0 { Badge("\(Int(p.videoSize.height))p") }
                if p.kind == .live { Badge("zapas \(p.cushionNow.s1) s") }
            }
            if p.kind == .live {
                if let now = p.epg.first {
                    let prog = max(0, min(1, Date().timeIntervalSince(now.start) / max(1, now.end.timeIntervalSince(now.start))))
                    HStack { Text("Teraz: \(now.title)").lineLimit(1); Spacer(); Text("\(hm(now.start)) – \(hm(now.end))").foregroundStyle(.secondary) }
                    ProgressView(value: prog).tint(accent)
                    if p.epg.count > 1 { Text("Później: \(p.epg[1].title) (\(hm(p.epg[1].start)))").foregroundStyle(.secondary).lineLimit(1) }
                }
                Text("▲▼ zmiana kanału · OK – panel · Menu – wyjście").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView(value: p.duration > 0 ? min(1, p.position / p.duration) : 0).tint(accent)
                HStack { Text(ts(p.position)); Spacer(); Text(ts(p.duration)) }.font(.caption).foregroundStyle(.secondary)
                Text("◀ 10 s · ▶ 30 s · ⏯ pauza · Menu – wyjście").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 30) {
                if p.kind == .live {
                    if !p.alts.isEmpty { Button("⇄ Zapasowe źródło (\(p.alts.count))") { p.switchAlt(); showOSD() }.focused($focus, equals: .alt) }
                    if let ch = p.channel {
                        Button(store.isFav("live", String(ch.id)) ? "★ W ulubionych" : "☆ Do ulubionych") { store.toggleFav("live", String(ch.id)); showOSD() }
                            .focused($focus, equals: .fav)
                    }
                } else {
                    Button(p.paused ? "▶ Odtwarzaj" : "⏸ Pauza") { p.togglePause(); showOSD() }.focused($focus, equals: .play)
                }
                Button("Dźwięk i napisy") { tracks = true }.focused($focus, equals: .tracks)
            }
        }
        .padding(60)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom).ignoresSafeArea())
    }

    private func hm(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
    private func ts(_ s: Double) -> String {
        let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct Badge: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View {
        Text(t).font(.caption).padding(.horizontal, 12).padding(.vertical, 4).background(Color.white.opacity(0.15), in: Capsule())
    }
}
