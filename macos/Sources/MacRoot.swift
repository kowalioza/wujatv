import SwiftUI
import AppKit

/// Kolory i drobne elementy interfejsu macOS (ta sama paleta co na Apple TV, rozmiary pod ekran komputera).
enum M {
    static let bg = Color(hex: "#0C0C10")
    static let side = Color(hex: "#101015")
    static let panel = Color(hex: "#131318")
    static let row = Color(hex: "#17171D")
    static let line = Color(hex: "#2E2E36")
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
            .padding(.horizontal, 14).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(primary ? M.light : M.row))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(primary ? Color.clear : M.line2, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Wiersz listy: podświetlenie po najechaniu, jasne tło dla zaznaczonego.
struct MRow: ButtonStyle {
    var selected = false
    var radius: CGFloat = 10
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, selected: selected, radius: radius) }
    struct RowBody: View {
        let configuration: Configuration
        let selected: Bool
        let radius: CGFloat
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(selected ? Color(hex: "#0C0C10") : W.textPrimary)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(selected ? W.focusFill : (hover ? Color.white.opacity(0.09) : Color.clear)))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hover = $0 }
        }
    }
}

/// Karta (panel) z obramowaniem.
struct MCard: ViewModifier {
    var pad: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(pad)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.panel))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(M.line, lineWidth: 1))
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
                        MacSidebar()
                        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .opacity(full ? 0 : 1)
                    .disabled(full)
                }
                if player.kind != .none {
                    let r = full ? CGRect(origin: .zero, size: geo.size) : previewRect
                    let show = full || (ui.section == .live && r.width > 10)
                    VideoSurface()
                        .frame(width: max(r.width, 1), height: max(r.height, 1))
                        .offset(x: r.minX, y: r.minY)
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(false)
                    if !full && show {
                        MacPreviewOverlay()
                            .frame(width: max(r.width, 1), height: max(r.height, 1))
                            .offset(x: r.minX, y: r.minY)
                    }
                }
                if full { MacPlayerOverlay().frame(width: geo.size.width, height: geo.size.height) }
                if let r = ev.due { reminder(r).frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing) }
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(MacPreviewKey.self) { previewRect = $0 }
        }
        .ignoresSafeArea()
        .onChange(of: ui.section) { s in
            // wyjście z Live TV: kanał z podglądu nie gra dalej w tle
            if s != .live && player.kind == .live && !player.fullscreen { player.stop() }
        }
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

// MARK: - Pasek boczny

struct MacSidebar: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var upd = MacUpdater.shared
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer().frame(height: 34)   // miejsce na przyciski okna
            HStack(spacing: 8) {
                Image("Logo").resizable().scaledToFit().frame(width: 30, height: 30)
                (Text("Bynio").foregroundColor(W.textPrimary) + Text("TV").foregroundColor(M.gold)).font(.system(size: 22, weight: .heavy))
                if lib.loading { ProgressView().controlSize(.small).padding(.leading, 4) }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
            TextField("Szukaj  ⌘F", text: $ui.query)
                .textFieldStyle(.plain).font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.row))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
                .focused($searchFocused)
                .padding(.bottom, 10)
                .onChange(of: ui.query) { q in if !q.isEmpty && ui.section != .search { ui.section = .search } }
                .onChange(of: ui.searchFocus) { _ in searchFocused = true }
            ForEach(Array(MacSection.main.enumerated()), id: \.element) { i, s in
                Button { ui.section = s } label: {
                    HStack {
                        Text(s.title).font(.system(size: 14, weight: ui.section == s ? .bold : .medium))
                        Spacer()
                        Text("⌘\(i + 1)").font(.system(size: 11, weight: .semibold)).opacity(0.6)
                    }
                    .padding(.horizontal, 12).frame(height: 36)
                }
                .buttonStyle(MRow(selected: ui.section == s, radius: 8))
            }
            Spacer(minLength: 16)
            if upd.newer {
                Button { ui.section = .settings } label: {
                    Label("Nowa wersja \(upd.latest ?? "")", systemImage: "arrow.down.circle.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(M.gold)
                        .padding(.horizontal, 12).frame(height: 32).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(MRow(radius: 8))
            }
            MLabel("KONTO").padding(.horizontal, 8).padding(.bottom, 4)
            Menu {
                ForEach(store.profiles) { p in
                    Button(p.id == store.currentId ? "✓ \(p.name)" : p.name) { switchTo(p) }
                }
            } label: {
                HStack { Text(store.profile?.name ?? "–").font(.system(size: 13, weight: .semibold)).lineLimit(1); Spacer(); Text("zmień").font(.system(size: 12)).foregroundStyle(M.dim) }
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 12).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(M.row))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
            Button { ui.section = .settings } label: {
                HStack { Text("Ustawienia").font(.system(size: 13, weight: ui.section == .settings ? .bold : .regular)); Spacer(); Text("⌘,").font(.system(size: 11)).opacity(0.6) }
                    .padding(.horizontal, 12).frame(height: 34)
            }
            .buttonStyle(MRow(selected: ui.section == .settings, radius: 8))
        }
        .padding(.horizontal, 12).padding(.bottom, 14)
        .frame(width: 216)
        .frame(maxHeight: .infinity)
        .background(M.side)
        .overlay(alignment: .trailing) { Rectangle().fill(Color(hex: "#26262E")).frame(width: 1) }
    }

    private func switchTo(_ p: Profile) {
        guard store.currentId != p.id else { return }
        PlayerModel.shared.stop()
        lib.reset()
        store.currentId = p.id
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
