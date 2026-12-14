import SwiftUI
import AppKit

/// Kolory i drobne elementy interfejsu macOS (ta sama paleta co na Apple TV, rozmiary pod ekran komputera).
enum M {
    static let bg = Color(hex: "#0B0B0F")
    static let side = Color(hex: "#0E0E13")
    static let panel = Color(hex: "#15151B")
    static let row = Color(hex: "#1A1A21")
    static let line = Color(hex: "#26262E")
    static let line2 = Color(hex: "#33333C")
    static let soft = Color(hex: "#B4B4BA")
    static let dim = Color(hex: "#A4A4AC")
    static let light = Color(hex: "#F2EEE6")
    static let dark = Color(hex: "#15130E")
    static let gold = Color(hex: "#C8A672")
}

struct MacPreviewKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

/// Złota etykieta sekcji.
struct MLabel: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View { Text(t).font(.system(size: 11, weight: .heavy)).tracking(1.5).foregroundStyle(M.gold) }
}

/// Przycisk: główny (jasny) albo zwykły (ciemny z obramowaniem).
struct MButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: primary ? .bold : .semibold))
            .foregroundStyle(primary ? M.dark : W.textPrimary)
            .padding(.horizontal, 16).frame(height: 34)
            .background(Capsule().fill(primary ? M.light : M.row))
            .overlay(Capsule().strokeBorder(primary ? Color.clear : M.line2, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// Wiersz listy: podświetlenie po najechaniu, jasne tło dla zaznaczonego.
struct MRow: ButtonStyle {
    var selected = false
    var radius: CGFloat = 10
    /// zaznaczenie złotym tłem i kreską z lewej (kategorie, zakładki) zamiast jasnego wypełnienia
    var accent = false
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, selected: selected, radius: radius, accent: accent) }
    struct RowBody: View {
        let configuration: Configuration
        let selected: Bool
        let radius: CGFloat
        let accent: Bool
        @State private var hover = false
        private var fill: Color {
            if selected { return accent ? M.gold.opacity(0.16) : W.focusFill }
            return hover ? Color.white.opacity(0.08) : Color.clear
        }
        var body: some View {
            configuration.label
                .foregroundStyle(selected && !accent ? Color(hex: "#0B0B0F") : W.textPrimary)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
                .overlay(alignment: .leading) { if selected && accent { Capsule().fill(M.gold).frame(width: 3).padding(.vertical, 6) } }
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hover = $0 }
        }
    }
}

/// Karta (panel) z obramowaniem.
struct MCard: ViewModifier {
    var pad: CGFloat = 18
    func body(content: Content) -> some View {
        content.padding(pad)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(M.panel))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(M.line, lineWidth: 1))
    }
}
extension View {
    func mCard(_ pad: CGFloat = 16) -> some View { modifier(MCard(pad: pad)) }
}

struct MacRoot: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var player = PlayerModel.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var upd = MacUpdater.shared
    @ObservedObject var ev = EventsModel.shared
    @State private var previewRect: CGRect = .zero

    private var full: Bool { player.kind == .vod || (player.kind == .live && player.fullscreen) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                M.bg
                if store.profile == nil {
                    MacProfileForm(editing: nil, done: {}).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        MacRail()
                        VStack(spacing: 0) {
                            MacTopBar()
                            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            // to, co gra, zostaje w dolnym pasku także podczas przeglądania innych zakładek
                            if player.kind == .live && !full { MacNowBar() }
                        }
                    }
                    .opacity(full ? 0 : 1)
                    .disabled(full)
                }
                if player.kind != .none {
                    let r = full ? CGRect(origin: .zero, size: geo.size) : previewRect
                    let show = full || r.width > 10
                    VideoSurface()
                        .frame(width: max(r.width, 1), height: max(r.height, 1))
                        .clipShape(RoundedRectangle(cornerRadius: full ? 0 : (ui.section == .live ? 16 : 8), style: .continuous))
                        .offset(x: r.minX, y: r.minY)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(false)
                    if !full && show {
                        if ui.section == .live {
                            MacPreviewOverlay()
                                .frame(width: max(r.width, 1), height: max(r.height, 1))
                                .offset(x: r.minX, y: r.minY)
                        } else {
                            // miniatura w dolnym pasku: klik = pełny ekran
                            Color.black.opacity(0.001).contentShape(Rectangle())
                                .frame(width: max(r.width, 1), height: max(r.height, 1))
                                .offset(x: r.minX, y: r.minY)
                                .onTapGesture { ui.toggleFull() }
                        }
                    }
                }
                if full { MacPlayerOverlay().frame(width: geo.size.width, height: geo.size.height) }
                if let r = ev.due { reminder(r).frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing) }
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(MacPreviewKey.self) { previewRect = $0 }
        }
        .ignoresSafeArea()
        .task(id: store.currentId) { await lib.load() }
        .task { await upd.check(auto: true) }
    }

    @ViewBuilder private var content: some View {
        switch ui.section {
        case .home: MacHome()
        case .live: MacLive()
        case .events: MacEvents()
        case .vod: MacMedia(sec: "vod")
        case .series: MacMedia(sec: "series")
        case .favs: MacFavs()
        case .search: MacSearch()
        case .settings: MacSettings()
        }
    }

    private func reminder(_ r: EventReminder) -> some View {
        Button { ev.switchToDue() } label: {
            HStack(spacing: 10) {
                Image(systemName: "bell.fill").foregroundStyle(M.gold)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Za chwilę: \(r.title)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("\(r.chName) · kliknij, aby przełączyć").font(.system(size: 11)).foregroundStyle(M.soft).lineLimit(1)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.top, 44).padding(.trailing, 20)
    }
}

// MARK: - Szyna z ikonami, górny pasek, pasek odtwarzania

extension MacSection {
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .live: return "tv"
        case .events: return "calendar"
        case .vod: return "film"
        case .series: return "rectangle.stack"
        case .favs: return "heart"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

/// Pozycja szyny: ikona z podpisem.
struct MRail: ButtonStyle {
    var selected = false
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View { RailBody(configuration: configuration, selected: selected, tint: tint) }
    struct RailBody: View {
        let configuration: Configuration
        let selected: Bool
        let tint: Color?
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(tint ?? (selected ? M.gold : (hover ? W.textPrimary : Color(hex: "#A9A9B2"))))
                .frame(width: 68, height: 52)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? M.gold.opacity(0.16) : (hover ? Color.white.opacity(0.07) : Color.clear)))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hover = $0 }
        }
    }
}

struct MacRail: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var upd = MacUpdater.shared

    var body: some View {
        VStack(spacing: 4) {
            Spacer().frame(height: 40)   // miejsce na przyciski okna
            Image("Logo").resizable().scaledToFit().frame(width: 46, height: 46)
            (Text("Bynio").foregroundColor(W.textPrimary) + Text("TV").foregroundColor(M.gold)).font(.system(size: 15, weight: .heavy)).padding(.bottom, 12)
            ForEach(MacSection.main) { s in item(s) }
            Spacer(minLength: 12)
            if upd.newer {
                Button { ui.section = .settings } label: { label("arrow.down.circle.fill", "Aktualizacja") }.buttonStyle(MRail(tint: M.gold))
            }
            Menu {
                ForEach(store.profiles) { p in
                    Button(p.id == store.currentId ? "✓ \(p.name)" : p.name) { switchTo(p) }
                }
            } label: { label("person.crop.circle", store.profile?.name ?? "Konto") }
            .menuStyle(.button).buttonStyle(MRail()).menuIndicator(.hidden)
            item(.settings)
        }
        .padding(.bottom, 12)
        .frame(width: 84)
        .frame(maxHeight: .infinity)
        .background(M.side)
        .overlay(alignment: .trailing) { Rectangle().fill(Color(hex: "#1E1E26")).frame(width: 1) }
    }

    private func label(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
            Text(text).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 2)
    }
    private func item(_ s: MacSection) -> some View {
        Button { ui.section = s } label: { label(s.icon, s.title) }.buttonStyle(MRail(selected: ui.section == s))
    }
    private func switchTo(_ p: Profile) {
        guard store.currentId != p.id else { return }
        PlayerModel.shared.stop()
        lib.reset()
        store.currentId = p.id
    }
}

/// Górny pasek: tytuł zakładki i wyszukiwarka (jedno pole dla całej aplikacji, ⌘F).
struct MacTopBar: View {
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @FocusState private var searchFocused: Bool

    private var title: String {
        if ui.section != .home { return ui.section.title }
        let h = Calendar.current.component(.hour, from: Date())
        return h >= 18 || h < 5 ? "Dobry wieczór" : "Dzień dobry"
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(title).font(.system(size: 26, weight: .heavy)).lineLimit(1)
            if lib.loading { ProgressView().controlSize(.small) }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: "#C9C9D1"))
                TextField("Szukaj kanału, filmu, serialu  ⌘F", text: $ui.query)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($searchFocused)
                if !ui.query.isEmpty {
                    Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(M.dim) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).frame(width: 340, height: 34)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .onChange(of: ui.query) { q in if !q.isEmpty && ui.section != .search { ui.section = .search } }
            .onChange(of: ui.searchFocus) { _ in searchFocused = true }
        }
        .padding(.horizontal, 28)
        .frame(height: 64)
    }
}

/// Dolny pasek z tym, co gra: miniatura, kanał i audycja, zmiana kanału, pauza, źródło, głośność, pełny ekran.
struct MacNowBar: View {
    @EnvironmentObject var store: Store
    @ObservedObject var p = PlayerModel.shared
    @ObservedObject var st = PlayerStats.shared
    @ObservedObject var ui = MacUI.shared

    var body: some View {
        HStack(spacing: 16) {
            thumb
            Button { ui.section = .live } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.channel?.name ?? p.title).font(.system(size: 15, weight: .heavy)).lineLimit(1)
                    Text(p.epg.first?.title ?? (p.epgLoaded ? "Brak informacji o programie" : " ")).font(.system(size: 12)).foregroundStyle(Color(hex: "#A9A9B2")).lineLimit(1)
                }
                .frame(width: 240, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    circle("chevron.up", 34) { p.zap(-1) }.help("Poprzedni kanał na liście (↑)")
                    Button { p.togglePause() } label: {
                        Image(systemName: p.paused ? "play.fill" : "pause.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(M.dark)
                            .frame(width: 42, height: 42).background(Circle().fill(M.light)).contentShape(Circle())
                    }.buttonStyle(.plain).help("Pauza (spacja)")
                    circle("chevron.down", 34) { p.zap(1) }.help("Następny kanał na liście (↓)")
                }
                progress
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                if let ch = p.channel {
                    let fav = store.isFav("live", String(ch.id))
                    Button { store.toggleFav("live", String(ch.id)) } label: {
                        Image(systemName: fav ? "heart.fill" : "heart").font(.system(size: 13)).foregroundStyle(fav ? M.gold : W.textPrimary)
                            .frame(width: 34, height: 34).overlay(Circle().strokeBorder(M.line2, lineWidth: 1)).contentShape(Circle())
                    }.buttonStyle(.plain).help("Ulubiony kanał")
                }
                MacAudioMenu()
                Button { p.switchAlt() } label: { Text(p.alts.isEmpty ? "Źródło" : "Źródło · \(p.alts.count)") }.buttonStyle(MPill()).disabled(p.alts.isEmpty)
                HStack(spacing: 6) {
                    Image(systemName: ui.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(Color(hex: "#A9A9B2"))
                    Slider(value: Binding(get: { ui.volume }, set: { ui.setVolume($0) }), in: 0...1).frame(width: 80).controlSize(.small)
                }
                Button { ui.toggleFull() } label: { Text("Pełny ekran") }.buttonStyle(MPill(gold: true)).help("Pełny ekran (F)")
                circle("xmark", 30) { p.stop() }.help("Zakończ oglądanie")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 78)
        .background(Color(hex: "#14141A"))
        .overlay(alignment: .top) { Rectangle().fill(M.line).frame(height: 1) }
    }

    /// miniatura: poza zakładką Live TV gra tu obraz kanału, w Live TV (obraz jest wyżej) – logo
    @ViewBuilder private var thumb: some View {
        if ui.section == .live {
            if let ch = p.channel { Logo(url: ch.icon, name: ch.name, radius: 8).frame(width: 108, height: 60) }
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black)
                .frame(width: 108, height: 60)
                .background(GeometryReader { g in Color.clear.preference(key: MacPreviewKey.self, value: g.frame(in: .named("root"))) })
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            if let e = p.epg.first {
                Text(hm(e.start)).monospacedDigit()
                TimelineView(.periodic(from: .now, by: 20)) { c in
                    ThinProgress(value: c.date.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)))
                }
                Text(hm(e.end)).monospacedDigit()
            } else {
                Text(st.streamLabel.isEmpty ? " " : st.streamLabel)
            }
        }
        .font(.system(size: 11)).foregroundStyle(Color(hex: "#A9A9B2"))
        .frame(maxWidth: 520)
    }

    private func circle(_ icon: String, _ d: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(W.textPrimary)
                .frame(width: d, height: d).overlay(Circle().strokeBorder(M.line2, lineWidth: 1)).contentShape(Circle())
        }.buttonStyle(.plain)
    }
}

/// Przycisk-pigułka (pasek odtwarzania, nagłówki).
struct MPill: ButtonStyle {
    var gold = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: gold ? .bold : .semibold))
            .foregroundStyle(gold ? M.dark : W.textPrimary)
            .padding(.horizontal, 14).frame(height: 34)
            .background(Capsule().fill(gold ? M.gold : Color.clear))
            .overlay(Capsule().strokeBorder(gold ? Color.clear : M.line2, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Konto

struct MacProfileForm: View {
    let editing: Profile?
    let done: () -> Void
    @EnvironmentObject var store: Store
    @State private var name = ""
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        VStack(spacing: 16) {
            Image("Logo").resizable().scaledToFit().frame(height: 84)
            Text(editing == nil ? "Dodaj konto Xtream" : "Edytuj konto").font(.system(size: 24, weight: .heavy))
            VStack(spacing: 10) {
                field("Nazwa (dowolna)", $name)
                field("Adres serwera, np. http://serwer.pl:8080", $server)
                field("Login", $user)
                SecureField("Hasło", text: $pass).textFieldStyle(.roundedBorder)
            }
            .frame(width: 420)
            Text("Masz konta na Apple TV? W przeglądarce otwórz stronę ustawień Apple TV, pobierz kopię zapasową i wgraj ją pod adresem http://\(localIPAddress() ?? "localhost"):\(String(LocalServer.shared.port)) (kod \(LocalServer.shared.code)).")
                .font(.system(size: 12)).foregroundStyle(M.soft).multilineTextAlignment(.center).frame(width: 460)
            if let e = err { Text(e).font(.system(size: 13)).foregroundStyle(W.bad).multilineTextAlignment(.center).frame(width: 460) }
            HStack(spacing: 12) {
                Button(busy ? "Sprawdzam…" : "Zapisz i zaloguj") { Task { await save() } }
                    .buttonStyle(MButton(primary: true)).disabled(busy || server.isEmpty || user.isEmpty)
                if !store.profiles.isEmpty { Button("Anuluj") { done() }.buttonStyle(MButton()) }
            }
        }
        .padding(32)
        .onAppear { if let p = editing { name = p.name; server = p.server; user = p.user; pass = p.pass } }
    }

    private func field(_ t: String, _ b: Binding<String>) -> some View {
        TextField(t, text: b).textFieldStyle(.roundedBorder)
    }

    private func save() async {
        busy = true; err = nil
        var p = editing ?? Profile(name: "", server: "", user: "", pass: "")
        p.name = name.isEmpty ? user : name; p.server = server; p.user = user; p.pass = pass
        do {
            _ = try await Xtream(p: p).login()
            if let i = store.profiles.firstIndex(where: { $0.id == p.id }) { store.profiles[i] = p } else { store.profiles.append(p) }
            Library.shared.reset()
            store.currentId = p.id
            busy = false
            done()
        } catch {
            busy = false
            err = "Nie udało się zalogować: \(error.localizedDescription)"
        }
    }
}

/// Karta-przycisk (wydarzenia): panel z obramowaniem, które rozjaśnia się po najechaniu.
struct MCardButton: ButtonStyle {
    var radius: CGFloat = 16
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration, radius: radius) }
    struct CardBody: View {
        let configuration: Configuration
        let radius: CGFloat
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? Color(hex: "#1C1C24") : M.panel))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(hover ? Color.white.opacity(0.3) : M.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hover = $0 }
        }
    }
}

/// Pole filtra w stylu górnej wyszukiwarki.
struct MField: ViewModifier {
    var width: CGFloat? = nil
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 14).frame(width: width, height: 32)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }
}
