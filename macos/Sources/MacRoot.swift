import SwiftUI
import AppKit

/// Wąskie okno: pasek boczny z samymi ikonami i ciaśniejsze kolumny (ustawiane przez MacRoot na podstawie szerokości okna).
private struct MacCompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var macCompact: Bool {
        get { self[MacCompactKey.self] }
        set { self[MacCompactKey.self] = newValue }
    }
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
            let compact = geo.size.width < 1180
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
                                .help("Pełny ekran (F)")
                        }
                    }
                }
                if full { MacPlayerOverlay().frame(width: geo.size.width, height: geo.size.height) }
                if let r = ev.due { reminder(r).frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing) }
            }
            .environment(\.macCompact, compact)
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
            HStack(spacing: 12) {
                Image(systemName: "bell.fill").font(.system(size: 14)).foregroundStyle(M.dark)
                    .frame(width: 32, height: 32).background(Circle().fill(M.goldFill))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Za chwilę: \(r.title)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("\(r.chName) · kliknij, aby przełączyć").font(.system(size: 11.5)).foregroundStyle(M.text2).lineLimit(1)
                }
            }
            .padding(.leading, 10).padding(.trailing, 16).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(M.active))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        }
        .buttonStyle(.plain)
        .padding(.top, 20).padding(.trailing, 24)
    }
}

// MARK: - Pasek boczny

extension MacSection {
    var icon: String {
        switch self {
        case .home: return "house"
        case .live: return "tv"
        case .events: return "calendar"
        case .vod: return "film"
        case .series: return "square.stack"
        case .favs: return "heart"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
    /// zakładki nad sekcją „Biblioteka”
    static let browse: [MacSection] = [.home, .live, .events, .vod, .series]
}

struct MacRail: View {
    @EnvironmentObject var store: Store
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @ObservedObject var upd = MacUpdater.shared
    @Environment(\.macCompact) private var compact

    var body: some View {
        VStack(alignment: compact ? .center : .leading, spacing: 4) {
            Spacer().frame(height: 46)   // miejsce na systemowe przyciski okna
            brand.padding(.bottom, 22)
            ForEach(MacSection.browse) { s in item(s) }
            if compact {
                Rectangle().fill(M.border).frame(width: 28, height: 1).padding(.vertical, 12)
            } else {
                MLabel("Biblioteka").padding(.leading, 14).padding(.top, 22).padding(.bottom, 6)
            }
            item(.favs)
            Spacer(minLength: 16)
            if upd.newer {
                Button { ui.section = .settings } label: { label("arrow.down.circle.fill", "Nowa wersja \(upd.latest ?? "")") }
                    .buttonStyle(MRail(compact: compact, tint: M.gold))
                    .help("Dostępna aktualizacja – Ustawienia")
            }
            item(.settings)
            Rectangle().fill(M.border).frame(height: 1).padding(.vertical, 10).padding(.horizontal, compact ? 6 : 4)
            account
        }
        .padding(.horizontal, compact ? 12 : 14).padding(.bottom, 14)
        .frame(width: compact ? 76 : 220)
        .frame(maxHeight: .infinity)
        .background(M.side)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.white.opacity(0.05)).frame(width: 1) }
    }

    @ViewBuilder private var brand: some View {
        if compact {
            Image("Logo").resizable().scaledToFit().frame(width: 40, height: 40).accessibilityLabel("BynioTV")
        } else {
            HStack(spacing: 10) {
                Image("Logo").resizable().scaledToFit().frame(width: 44, height: 44)
                (Text("Bynio").foregroundColor(M.text) + Text("TV").foregroundColor(M.gold))
                    .font(.system(size: 22, weight: .bold)).tracking(-0.3)
                if lib.loading { ProgressView().controlSize(.small).padding(.leading, 2) }
            }
            .padding(.leading, 6)
            .accessibilityElement(children: .combine)
        }
    }

    private func label(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 22)
            if !compact { Text(text).font(MFont.nav).lineLimit(1) }
        }
        .padding(.horizontal, compact ? 0 : 12)
        .frame(maxWidth: compact ? .infinity : nil, alignment: compact ? .center : .leading)
    }

    private func item(_ s: MacSection) -> some View {
        Button { ui.section = s } label: { label(s.icon, s.title) }
            .buttonStyle(MRail(selected: ui.section == s, compact: compact))
            .help(shortcut(s))
    }

    private func shortcut(_ s: MacSection) -> String {
        if s == .settings { return "Ustawienia (⌘,)" }
        if let i = MacSection.main.firstIndex(of: s) { return "\(s.title) (⌘\(i + 1))" }
        return s.title
    }

    /// bieżące konto; menu przełącza konta (jak wcześniej) i prowadzi do ustawień kont
    private var account: some View {
        Menu {
            ForEach(store.profiles) { p in
                Button(p.id == store.currentId ? "✓ \(p.name)" : p.name) { switchTo(p) }
            }
            Divider()
            Button("Zarządzaj kontami…") { ui.section = .settings }
        } label: {
            HStack(spacing: 10) {
                Text(String((store.profile?.name ?? "?").prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(M.goldHi)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(M.gold.opacity(0.18)))
                if !compact {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.profile?.name ?? "Konto").font(.system(size: 13, weight: .semibold)).foregroundStyle(M.text).lineLimit(1)
                        Text(store.profiles.count > 1 ? "Kliknij, aby zmienić konto" : "Konto Xtream").font(.system(size: 11)).foregroundStyle(M.text3).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(M.text3)
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .frame(maxWidth: compact ? .infinity : nil, alignment: compact ? .center : .leading)
        }
        .menuStyle(.button).buttonStyle(MRail(compact: compact)).menuIndicator(.hidden)
        .help("Konto: \(store.profile?.name ?? "–")")
    }

    private func switchTo(_ p: Profile) {
        guard store.currentId != p.id else { return }
        PlayerModel.shared.stop()
        lib.reset()
        store.currentId = p.id
    }
}

// MARK: - Górny pasek

/// Tytuł zakładki (na ekranie Start powitanie) i wyszukiwarka – jedno pole dla całej aplikacji, ⌘F.
struct MacTopBar: View {
    @ObservedObject var lib = Library.shared
    @ObservedObject var ui = MacUI.shared
    @FocusState private var searchFocused: Bool
    @Environment(\.macCompact) private var compact

    private var title: String {
        if ui.section != .home { return ui.section.title }
        let h = Calendar.current.component(.hour, from: Date())
        return h >= 18 || h < 5 ? "Dobry wieczór" : "Dzień dobry"
    }

    var body: some View {
        HStack(spacing: 16) {
            Text(title).font(MFont.screen).tracking(-0.4).foregroundStyle(M.text).lineLimit(1)
            if lib.loading { ProgressView().controlSize(.small) }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(M.text2)
                TextField("Szukaj kanałów, filmów i seriali", text: $ui.query)
                    .textFieldStyle(.plain).font(.system(size: 13.5))
                    .focused($searchFocused)
                if !ui.query.isEmpty {
                    Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(M.text3) }
                        .buttonStyle(.plain).help("Wyczyść")
                } else {
                    Text("⌘F").font(.system(size: 11, weight: .medium)).foregroundStyle(M.text3)
                        .padding(.horizontal, 6).frame(height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(M.line2, lineWidth: 1))
                }
            }
            .padding(.horizontal, 14).frame(width: compact ? 300 : 380, height: 40)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(M.surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(searchFocused ? M.gold.opacity(0.55) : M.border, lineWidth: 1))
            .onChange(of: ui.query) { q in if !q.isEmpty && ui.section != .search { ui.section = .search } }
            .onChange(of: ui.searchFocus) { _ in searchFocused = true }
        }
        .padding(.horizontal, compact ? 24 : 36)
        .frame(height: 76)
    }
}

// MARK: - Pasek odtwarzania

/// Dolny pasek z tym, co gra: miniatura, kanał i audycja, zmiana kanału, pauza, postęp, głośność, ulubione, źródło, pełny ekran, zakończenie.
struct MacNowBar: View {
    @EnvironmentObject var store: Store
    @ObservedObject var p = PlayerModel.shared
    // PlayerStats czyta tylko MacStatsLine (rzadsze przeliczanie paska)
    @ObservedObject var ui = MacUI.shared
    @Environment(\.macCompact) private var compact

    var body: some View {
        HStack(spacing: compact ? 12 : 18) {
            thumb
            Button { ui.section = .live } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if !p.paused && !p.timeshift { Circle().fill(M.live).frame(width: 6, height: 6) }
                        Text(p.channel?.name ?? p.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(M.text).lineLimit(1)
                    }
                    Text(p.epg.first?.title ?? (p.epgLoaded ? "Brak informacji o programie" : " ")).font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(1)
                }
                .frame(minWidth: 110, maxWidth: compact ? 150 : 240, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Przejdź do Live TV")
            VStack(spacing: 6) {
                HStack(spacing: 12) {
                    Button { p.zap(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(MIconButton(size: 32)).help("Poprzedni kanał na liście (↑)")
                    Button { p.togglePause() } label: { Image(systemName: p.paused ? "play.fill" : "pause.fill") }.buttonStyle(MIconButton(size: 42, gold: true)).help("Pauza (spacja)")
                    Button { p.zap(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(MIconButton(size: 32)).help("Następny kanał na liście (↓)")
                }
                progress
            }
            .frame(minWidth: 140, maxWidth: .infinity)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: ui.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(M.text2).frame(width: 16)
                    Slider(value: Binding(get: { ui.volume }, set: { ui.setVolume($0) }), in: 0...1).frame(width: compact ? 60 : 90).controlSize(.small).tint(M.gold)
                }
                .padding(.trailing, 4)
                if let ch = p.channel {
                    let fav = store.isFav("live", String(ch.id))
                    Button { store.toggleFav("live", String(ch.id)) } label: { Image(systemName: fav ? "heart.fill" : "heart") }
                        .buttonStyle(MIconButton(size: 34, tint: fav ? M.gold : nil)).help(fav ? "Usuń z ulubionych" : "Dodaj do ulubionych")
                }
                MacAudioMenu()
                Button { p.switchAlt() } label: { Text(p.alts.isEmpty ? "Źródło" : "Źródło · \(p.alts.count)") }.buttonStyle(MPill()).disabled(p.alts.isEmpty)
                    .help(p.alts.isEmpty ? "Ten kanał ma jedno źródło" : "Przełącz na zapasowe źródło")
                Button { ui.toggleFull() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(MIconButton(size: 34)).help("Pełny ekran (F)")
                Button { p.stop() } label: { Image(systemName: "xmark") }.buttonStyle(MIconButton(size: 34)).help("Zakończ oglądanie")
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .frame(height: 86)
        .background(M.side)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
    }

    /// miniatura: poza zakładką Live TV gra tu obraz kanału, w Live TV (obraz jest wyżej) – logo
    @ViewBuilder private var thumb: some View {
        let w: CGFloat = compact ? 96 : 112
        if ui.section == .live {
            if let ch = p.channel { Logo(url: ch.icon, name: ch.name, radius: 8).frame(width: w, height: w * 9 / 16) }
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black)
                .frame(width: w, height: w * 9 / 16)
                .background(GeometryReader { g in Color.clear.preference(key: MacPreviewKey.self, value: g.frame(in: .named("root"))) })
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            if let e = p.epg.first {
                Text(hm(e.start)).monospacedDigit()
                MTimeProgress(start: e.start, end: e.end)
                Text(hm(e.end)).monospacedDigit()
            } else {
                MacStatsLine(style: .label)
            }
        }
        .font(.system(size: 11)).foregroundStyle(M.text3)
        .frame(maxWidth: 480)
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
        VStack(spacing: 18) {
            Image("Logo").resizable().scaledToFit().frame(height: 84)
            Text(editing == nil ? "Dodaj konto Xtream" : "Edytuj konto").font(.system(size: 24, weight: .bold))
            VStack(spacing: 10) {
                field("Nazwa (dowolna)", $name)
                field("Adres serwera, np. http://serwer.pl:8080", $server)
                field("Login", $user)
                SecureField("Hasło", text: $pass).textFieldStyle(.roundedBorder)
            }
            .frame(width: 420)
            Text("Masz konta na Apple TV? W przeglądarce otwórz stronę ustawień Apple TV, pobierz kopię zapasową i wgraj ją pod adresem http://\(localIPAddress() ?? "localhost"):\(String(LocalServer.shared.port)) (kod \(LocalServer.shared.code)).")
                .font(.system(size: 12)).foregroundStyle(M.text2).multilineTextAlignment(.center).frame(width: 460)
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
