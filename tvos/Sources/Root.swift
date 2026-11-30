import SwiftUI

enum NavSection: String, CaseIterable, Identifiable {
    case home, live, vod, series, favs, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Start"
        case .live: return "Live TV"
        case .vod: return "Filmy"
        case .series: return "Seriale"
        case .favs: return "Ulubione"
        case .settings: return "Ustawienia"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .live: return "tv"
        case .vod: return "film"
        case .series: return "rectangle.stack"
        case .favs: return "heart"
        case .settings: return "gearshape"
        }
    }
}

struct PreviewRectKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var section: NavSection = .home
    @Published var liveCat: String?
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var player = PlayerModel.shared
    @ObservedObject var upd = Updater.shared
    @ObservedObject var nav = Nav.shared
    @State private var previewRect: CGRect = .zero
    @State private var showUpd = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Backdrop()
                if store.profile == nil {
                    ProfileForm(editing: nil).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        Sidebar()
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.top, 50).padding(.trailing, 60).padding(.bottom, 40)
                    }
                    .disabled(player.fullscreen)
                    .opacity(player.fullscreen ? 0 : 1)
                }
                // Jeden obraz VLC: w podglądzie Live TV albo na całym ekranie
                if player.kind != .none {
                    let full = player.fullscreen || player.kind == .vod
                    let r = full ? CGRect(origin: .zero, size: geo.size) : previewRect
                    VLCView()
                        .frame(width: max(r.width, 1), height: max(r.height, 1))
                        .clipShape(RoundedRectangle(cornerRadius: full ? 0 : 16))
                        .offset(x: r.minX, y: r.minY)
                        .opacity(full || (nav.section == .live && r.width > 10) ? 1 : 0)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.25), value: full)
                }
                if player.fullscreen || player.kind == .vod {
                    FullscreenOverlay().frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(PreviewRectKey.self) { previewRect = $0 }
        }
        .ignoresSafeArea()
        .onChange(of: nav.section) { s in
            if s != .live && player.kind == .live && !player.fullscreen { player.stop() }
        }
        .task(id: store.currentId) { await lib.load() }
        .task {
            await upd.check()
            if upd.newer, let v = upd.latest, store.settings.updSeen != v { store.settings.updSeen = v; showUpd = true }
        }
        .alert("Dostępna nowa wersja \(upd.latest ?? "")", isPresented: $showUpd) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(upd.notes.map { "• " + $0 }.joined(separator: "\n") + "\n\nATVLoadly zainstaluje ją, gdy w jego ustawieniach śledzisz wydania WUJA TV z GitHuba (Ustawienia → Aktualizacje w aplikacji).")
        }
    }

    @ViewBuilder private var content: some View {
        switch nav.section {
        case .home: HomeView()
        case .live: LiveView()
        case .vod: VodView()
        case .series: SeriesView()
        case .favs: FavsView()
        case .settings: SettingsView()
        }
    }
}

struct Sidebar: View {
    @ObservedObject var nav = Nav.shared
    @ObservedObject var lib = Library.shared
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image("Logo").resizable().scaledToFit().frame(width: 120, height: 120).clipShape(RoundedRectangle(cornerRadius: 24))
                .padding(.bottom, 24).padding(.leading, 10)
            ForEach([NavSection.home, .live, .vod, .series], id: \.self) { item($0) }
            Divider().overlay(T.border).padding(.vertical, 10)
            item(.favs)
            item(.settings)
            Spacer()
            if let p = store.profile {
                Text("👤 " + p.name).font(.system(size: 20)).foregroundStyle(T.text2).lineLimit(1).padding(.leading, 12)
            }
            if lib.loading { HStack { ProgressView(); Text("Wczytuję listy…").font(.system(size: 20)).foregroundStyle(T.text2) }.padding(.leading, 12) }
        }
        .padding(.vertical, 50).padding(.horizontal, 26)
        .frame(width: 330)
        .frame(maxHeight: .infinity)
        .background(T.surface.opacity(0.6))
        .overlay(Rectangle().fill(T.border).frame(width: 1), alignment: .trailing)
        .focusSection()
    }

    private func item(_ s: NavSection) -> some View {
        Button { nav.section = s } label: {
            HStack(spacing: 18) {
                Image(systemName: s.icon).font(.system(size: 26, weight: .semibold)).frame(width: 34)
                Text(s.title).font(.system(size: 28, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(nav.section == s ? .white : T.text2)
        }
        .buttonStyle(CardStyle(selected: nav.section == s, radius: 14, padH: 18, padV: 14))
    }
}
