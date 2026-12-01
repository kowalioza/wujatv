import SwiftUI

enum NavSection: String, CaseIterable, Identifiable {
    case home, live, events, vod, series, favs, search, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Start"
        case .live: return "Live TV"
        case .events: return "Wydarzenia"
        case .vod: return "Filmy"
        case .series: return "Seriale"
        case .favs: return "Ulubione"
        case .search: return "Szukaj"
        case .settings: return "Ustawienia"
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
    @FocusState private var barFocus: NavSection?
    @State private var pendingLink: URL?

    /// Odnośniki z górnej półki Apple TV: wujatv://vod/<klucz> oraz wujatv://live/<id kanału>.
    private func openLink() {
        guard let u = pendingLink, store.profile != nil else { return }
        let arg = u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if u.host == "vod" {
            pendingLink = nil
            if let r = store.recentVod.first(where: { $0.key == arg }), let url = URL(string: r.url) {
                player.playVOD(url: url, title: r.title, key: r.key, name: r.name, season: r.season, episode: r.episode, image: r.image)
            }
        } else if u.host == "live", let id = Int(arg) {
            guard let ch = lib.channels.first(where: { $0.id == id }) else { return }   // listy jeszcze się wczytują – wrócimy tu po wczytaniu
            pendingLink = nil
            nav.section = .live
            player.playLive(ch, in: lib.chByCat[ch.catId] ?? [ch])
            player.fullscreen = true
        } else { pendingLink = nil }
    }

    private var full: Bool { player.fullscreen || player.kind == .vod }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Backdrop()
                if store.profile == nil {
                    ProfileForm(editing: nil).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ZStack(alignment: .top) {
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .onExitCommand { barFocus = nav.section }   // Menu w treści wraca na górny pasek
                        TopBar(focus: $barFocus)
                    }
                    .disabled(full)
                    .opacity(full ? 0 : 1)
                }
                // Jeden obraz odtwarzacza: w podglądzie Live TV albo na całym ekranie
                if player.kind != .none {
                    let r = full ? (player.miniRect ?? CGRect(origin: .zero, size: geo.size)) : previewRect
                    VLCView()
                        .frame(width: max(r.width, 1), height: max(r.height, 1))
                        .clipShape(RoundedRectangle(cornerRadius: full && player.miniRect == nil ? 0 : 20, style: .continuous))
                        .offset(x: r.minX, y: r.minY)
                        .opacity(full || (nav.section == .live && r.width > 10) ? 1 : 0)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.25), value: full)
                        .animation(.easeInOut(duration: 0.2), value: player.miniRect)
                }
                if full {
                    if player.kind == .live { LiveOverlay().frame(width: geo.size.width, height: geo.size.height) }
                    else { VodOverlay().frame(width: geo.size.width, height: geo.size.height) }
                }
                ReminderBanner(inPlayer: full).frame(width: geo.size.width, height: geo.size.height)
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(PreviewRectKey.self) { previewRect = $0 }
        }
        .ignoresSafeArea()
        .onChange(of: player.fullscreen) { f in
            // wyjście z pełnego ekranu poza Live TV (Start, Wydarzenia, Ulubione): nie zostawiamy kanału grającego w tle
            if !f && player.kind == .live && nav.section != .live { player.stop() }
        }
        .onChange(of: nav.section) { s in
            if s != .live && player.kind == .live && !player.fullscreen { player.stop() }
        }
        .task(id: store.currentId) { await lib.load() }
        .onOpenURL { u in pendingLink = u; openLink() }
        .onChange(of: lib.channels.count) { _ in openLink() }
        .task {
            await upd.check()
            if upd.newer, let v = upd.latest, store.settings.updSeen != v { store.settings.updSeen = v; showUpd = true }
        }
        .alert("Dostępna nowa wersja \(upd.latest ?? "")", isPresented: $showUpd) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(upd.notes.map { "• " + $0 }.joined(separator: "\n") + "\n\nATVLoadly zainstaluje ją w nocy albo po kliknięciu aktualizacji.")
        }
    }

    @ViewBuilder private var content: some View {
        switch nav.section {
        case .home: HomeView().padding(.top, 170)
        case .live: LiveView().padding(.top, 170)
        case .events: EventsView().padding(.top, 170)
        case .vod: VodView().padding(.top, 170)
        case .series: SeriesView().padding(.top, 170)
        case .favs: FavsView().padding(.top, 170)
        case .search: SearchView().padding(.top, 170)
        case .settings: SettingsView().padding(.top, 170)
        }
    }
}

/// Pływający górny pasek: logo, kapsuła zakładek, ustawienia. Zakładka zmienia się po najechaniu (jak w aplikacjach Apple).
struct TopBar: View {
    var focus: FocusState<NavSection?>.Binding
    @ObservedObject var nav = Nav.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var ev = EventsModel.shared

    var body: some View {
        ZStack {
            HStack(spacing: 14) {
                Image("Logo").resizable().scaledToFit().frame(width: 64, height: 64)
                if ev.due == nil { (Text("Bynio").foregroundColor(W.textPrimary) + Text("TV").foregroundColor(W.accentRuby)).font(.system(size: 32, weight: .heavy)) }
                if lib.loading { ProgressView().padding(.leading, 10) }
                Spacer()
            }
            HStack(spacing: 4) {
                ForEach([NavSection.home, .live, .events, .vod, .series, .favs], id: \.self) { s in
                    Button { nav.section = s } label: { Text(s.title) }
                        .buttonStyle(TabStyle(active: nav.section == s))
                        .focused(focus, equals: s)
                }
                Button { nav.section = .search } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(TabStyle(active: nav.section == .search))
                    .focused(focus, equals: .search)
                // Ustawienia są zwykłą zakładką w tej samej kapsule – dojście pilotem jak do każdej innej
                Button { nav.section = .settings } label: { Image(systemName: "gearshape.fill") }
                    .buttonStyle(TabStyle(active: nav.section == .settings))
                    .focused(focus, equals: .settings)
                if ev.due != nil {
                    Button { ev.switchToDue() } label: { Label("Przełącz", systemImage: "bell.fill") }
                        .buttonStyle(TabStyle(active: true))
                }
            }
            .padding(8)
            .wujaGlassCapsule()
        }
        .padding(.horizontal, W.marginH).padding(.top, W.marginV)
        .focusSection()
        .defaultFocus(focus, nav.section)
        .onChange(of: focus.wrappedValue) { f in
            if let f = f, f != nav.section { nav.section = f }
        }
    }
}

struct TabStyle: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View { TabBody(configuration: configuration, active: active) }
    struct TabBody: View {
        let configuration: Configuration
        let active: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(active || focused ? W.focusText : W.textPrimary.opacity(0.85))
                .padding(.horizontal, 21).padding(.vertical, 14)
                .background(Capsule().fill(focused ? W.focusFill : (active ? W.focusFill.opacity(0.9) : Color.clear)))
                .scaleEffect(focused ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 18, y: 8)
                .animation(W.spring, value: focused)
                .animation(W.spring, value: active)
        }
    }
}
