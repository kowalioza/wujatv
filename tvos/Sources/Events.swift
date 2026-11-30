import SwiftUI

/// Wydarzenie na żywo zebrane z programu TV; jedno wydarzenie może mieć kilka źródeł (HD / FHD / 4K / zapasowe).
struct LiveEvent: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var channels: [Channel]
    let badge: String
}

struct EventReminder: Codable, Hashable { var id: String; var title: String; var start: Double; var chId: Int; var chName: String }

enum EventRules {
    /// domyślne słowa kluczowe → dyscyplina (plakietka na karcie)
    static let defaults: [(String, String)] = [
        ("Liga Mistrzów", "Piłka nożna"), ("Liga Europy", "Piłka nożna"), ("Liga Konferencji", "Piłka nożna"), ("Premier League", "Piłka nożna"),
        ("Ekstraklasa", "Piłka nożna"), ("La Liga", "Piłka nożna"), ("Serie A", "Piłka nożna"), ("Bundesliga", "Piłka nożna"), ("Ligue 1", "Piłka nożna"),
        ("Puchar Polski", "Piłka nożna"), ("piłka nożna", "Piłka nożna"), ("NBA", "Koszykówka"), ("Euroliga", "Koszykówka"), ("koszykówka", "Koszykówka"),
        ("F1", "Formuła 1"), ("Formuła 1", "Formuła 1"), ("Grand Prix", "Sporty motorowe"), ("MotoGP", "Sporty motorowe"), ("żużel", "Żużel"),
        ("UFC", "MMA"), ("KSW", "MMA"), ("MMA", "MMA"), ("boks", "Boks"), ("siatkówka", "Siatkówka"), ("PlusLiga", "Siatkówka"),
        ("tenis", "Tenis"), ("ATP", "Tenis"), ("WTA", "Tenis"), ("Wimbledon", "Tenis"), ("skoki narciarskie", "Skoki narciarskie"),
        ("piłka ręczna", "Piłka ręczna"), ("NHL", "Hokej"), ("hokej", "Hokej"), ("NFL", "Futbol amerykański"), ("na żywo", "Na żywo"), ("LIVE", "Na żywo")
    ]
    static var defaultKeywords: [String] { defaults.map { $0.0 } }
    static let repeatWords = ["powtórka", "powt.", "skrót", "skroty", "skróty", "magazyn", "retransmisja", "highlights", "podsumowanie", "studio"]
    static let sportCat = #"sport|ppv|eleven|viaplay|dazn|canal\+|polsat|ufc|nba|f1|mma|boks|liga"#

    /// słowo kluczowe jako całe słowo (żeby „F1” nie łapało „F16”, a „LIVE” – „Oliver”)
    static func matcher(_ words: [String]) -> NSRegularExpression? {
        let parts = words.map { fold($0).trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }.map { NSRegularExpression.escapedPattern(for: $0) }
        guard !parts.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(" + parts.joined(separator: "|") + ")(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }
    static func quality(_ name: String) -> Int {
        let n = name.lowercased()
        var q = 1
        if n.contains("4k") || n.contains("uhd") { q = 4 } else if n.contains("fhd") || n.contains("1080") || n.contains("ᶠᴴᴰ") { q = 3 } else if n.contains("hd") || n.contains("ᴴᴰ") { q = 2 }
        return q * 10 + (n.contains("50fps") || n.contains("raw") || n.contains("ᴿᴬᵂ") ? 1 : 0)
    }
}

@MainActor
final class EventsModel: ObservableObject {
    static let shared = EventsModel()
    @Published var events: [LiveEvent] = []
    @Published var loading = false
    @Published var info = ""
    @Published var reminders: [String: EventReminder] = [:] { didSet { if let d = try? JSONEncoder().encode(reminders) { UserDefaults.standard.set(d, forKey: "evRem") } } }
    /// przypomnienie, którego wydarzenie zaczyna się za chwilę (baner)
    @Published var due: EventReminder?
    private var dueUntil = Date.distantPast
    private var loadedAt = Date.distantPast
    private var loadedFor = ""
    private var timer: Timer?
    private var epgCache: [String: (at: Date, items: [EpgItem])] = [:]

    init() {
        if let d = UserDefaults.standard.data(forKey: "evRem"), let r = try? JSONDecoder().decode([String: EventReminder].self, from: d) { reminders = r }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    private func tick() {
        let now = Date().timeIntervalSince1970
        if due != nil && Date() > dueUntil { due = nil }
        for (k, r) in reminders {
            if r.start - now <= 60 {
                reminders[k] = nil
                if r.start - now > -300 { due = r; dueUntil = Date().addingTimeInterval(75); dlog("wydarzenia", "przypomnienie: „\(r.title)” na „\(r.chName)”") }
            }
        }
    }

    func toggleReminder(_ e: LiveEvent) {
        if reminders[e.id] != nil { reminders[e.id] = nil; return }
        guard let ch = e.channels.first else { return }
        reminders[e.id] = EventReminder(id: e.id, title: e.title, start: e.start.timeIntervalSince1970, chId: ch.id, chName: ch.name)
    }

    /// przełączenie na kanał z przypomnienia
    func switchToDue() {
        guard let r = due, let ch = Library.shared.chById[r.chId] else { due = nil; return }
        due = nil
        PlayerModel.shared.playLive(ch, in: Library.shared.chByCat[ch.catId] ?? [ch])
        PlayerModel.shared.fullscreen = true
    }

    func play(_ e: LiveEvent, _ ch: Channel? = nil) {
        guard let c = ch ?? e.channels.first else { return }
        PlayerModel.shared.playLive(c, in: e.channels.count > 1 ? e.channels : (Library.shared.chByCat[c.catId] ?? [c]))
        PlayerModel.shared.fullscreen = true
    }

    /// Kategorie objęte Centrum wydarzeń: wskazane w ustawieniach albo dobrane automatycznie (sportowe: przypięte lub polskie).
    func eventCats() -> [Category] {
        let store = Store.shared, lib = Library.shared
        let hidden = store.edit(store.editKey("live", "cats")).hidden
        let visible = lib.liveCats.filter { !hidden.contains($0.id) }
        if let chosen = store.settings.evCats[store.currentId ?? "-"], !chosen.isEmpty {
            let s = Set(chosen)
            return visible.filter { s.contains($0.id) }
        }
        let sporty = visible.filter { $0.name.range(of: EventRules.sportCat, options: [.regularExpression, .caseInsensitive]) != nil }
        let pins = Set(store.pins[store.key("live")] ?? [])
        let pl = sporty.filter { pins.contains($0.id) || $0.name.range(of: #"(^|[^a-z])(pl|pol|polska|poland)([^a-z]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil }
        return Array((pl.isEmpty ? sporty : pl).prefix(12))
    }

    func refresh(force: Bool = false) async {
        let store = Store.shared, lib = Library.shared
        guard let p = store.profile, !lib.channels.isEmpty, !loading else { return }
        let sig = "\(p.id)|\(store.settings.evKeywords.joined(separator: ","))|\(store.settings.evNoRepeats)|\(store.settings.evCats[p.id]?.joined(separator: ",") ?? "")"
        if !force, sig == loadedFor, Date().timeIntervalSince(loadedAt) < 600 { return }
        loading = true; defer { loading = false }
        let t0 = Date()
        let api = Xtream(p: p)
        let hiddenCh = store.edit(store.editKey("live", "ch")).hidden
        let hiddenCats = store.edit(store.editKey("live", "cats")).hidden
        func visible(_ c: Channel) -> Bool { !hiddenCats.contains(c.catId) && !hiddenCh.contains(String(c.id)) }

        // 1. kanały z kategorii wydarzeń, pogrupowane w warianty tego samego kanału
        let cats = eventCats()
        let catName = Dictionary(cats.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: [Channel]] = [:]
        var order: [String] = []
        for c in cats {
            for ch in (lib.chByCat[c.id] ?? []) where visible(ch) {
                let k = altKey(ch.name)
                if k.isEmpty { continue }
                if groups[k] == nil { order.append(k) }
                groups[k, default: []].append(ch)
            }
        }
        if order.count > 140 { order = Array(order.prefix(140)) }
        info = "Sprawdzam program \(order.count) kanałów…"

        // 2. program: dostawca (jedno zapytanie na grupę wariantów, 6 naraz, pamięć 15 min), a gdy pusty – zewnętrzny
        let useExt = store.settings.extEpg
        var epg: [String: [EpgItem]] = [:]
        var need: [(String, [Int])] = []
        for k in order {
            if let c = epgCache[k], Date().timeIntervalSince(c.at) < 900, !force { epg[k] = c.items } else {
                let g = groups[k] ?? []
                need.append((k, (g.filter { $0.epgId != nil } + g.filter { $0.epgId == nil }).prefix(2).map { $0.id }))
            }
        }
        let fetched: [(String, [EpgItem])] = await withTaskGroup(of: (String, [EpgItem]).self, returning: [(String, [EpgItem])].self) { tg in
            var out: [(String, [EpgItem])] = []
            var idx = 0, running = 0
            while idx < need.count || running > 0 {
                while running < 6, idx < need.count {
                    let n = need[idx]; idx += 1; running += 1
                    tg.addTask {
                        for id in n.1 { let e = await api.shortEpg(id, limit: 24); if !e.isEmpty { return (n.0, e) } }
                        return (n.0, [])
                    }
                }
                guard let r = await tg.next() else { break }
                running -= 1
                out.append(r)
            }
            return out
        }
        for r in fetched { epg[r.0] = r.1; epgCache[r.0] = (Date(), r.1) }
        var ext: [String: [EpgItem]] = [:]
        if useExt { ext = await ExtEpg.shared.all() }
        for k in order where (epg[k] ?? []).isEmpty { if let e = ext[k] { epg[k] = e } }

        // 3. reguły
        let kw = store.settings.evKeywords
        let re = EventRules.matcher(kw)
        let disc = Dictionary(EventRules.defaults.map { (fold($0.0).lowercased(), $0.1) }, uniquingKeysWith: { a, _ in a })
        let noRep = store.settings.evNoRepeats
        let repRe = EventRules.matcher(EventRules.repeatWords)
        let now = Date()
        let cal = Calendar.current
        let horizon = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(48 * 3600)
        func keyword(_ title: String) -> String? {
            let f = fold(title) as NSString
            guard let m = re?.firstMatch(in: f as String, range: NSRange(location: 0, length: f.length)) else { return nil }
            return f.substring(with: m.range)
        }
        func isRepeat(_ title: String) -> Bool {
            let f = fold(title)
            return repRe?.firstMatch(in: f, range: NSRange(location: 0, length: (f as NSString).length)) != nil
        }
        var merged: [String: LiveEvent] = [:]
        func add(_ item: EpgItem, _ chans: [Channel], _ badge: String) {
            guard item.end > now, item.start < horizon, item.end.timeIntervalSince(item.start) >= 600 else { return }
            let slot = Int(item.start.timeIntervalSince1970 / 600)
            let id = fold(item.title).lowercased().filter { $0.isLetter || $0.isNumber } + "@\(slot)"
            if var e = merged[id] {
                for c in chans where !e.channels.contains(c) { e.channels.append(c) }
                merged[id] = e
            } else { merged[id] = LiveEvent(id: id, title: item.title, start: item.start, end: item.end, channels: chans, badge: badge) }
        }
        // a) kanały z kategorii wydarzeń: wszystko poza powtórkami
        for k in order {
            let chans = groups[k] ?? []
            for item in epg[k] ?? [] {
                let hit = keyword(item.title)
                if noRep && isRepeat(item.title) && hit == nil { continue }
                let badge = hit.flatMap { disc[$0.lowercased()] ?? $0 } ?? (chans.first.flatMap { catName[$0.catId] } ?? "Sport")
                add(item, chans, badge)
            }
        }
        // b) słowa kluczowe w zewnętrznym programie – wszystkie widoczne kanały konta
        if re != nil {
            for (k, items) in ext where groups[k] == nil {
                let chans = lib.channels(forAltKey: k).filter(visible)
                if chans.isEmpty { continue }
                for item in items {
                    guard let hit = keyword(item.title) else { continue }
                    if noRep && isRepeat(item.title) { continue }
                    add(item, chans, disc[hit.lowercased()] ?? hit)
                }
            }
        }
        events = merged.values.map { e in
            var e = e
            e.channels.sort { EventRules.quality($0.name) > EventRules.quality($1.name) }
            return e
        }.sorted { $0.start == $1.start ? $0.title < $1.title : $0.start < $1.start }
        loadedAt = Date(); loadedFor = sig
        info = cats.isEmpty ? "Brak kategorii sportowych – wskaż je w ustawieniach z przeglądarki (Centrum wydarzeń)." : ""
        dlog("wydarzenia", "kategorii: \(cats.count), kanałów (grup): \(order.count), zapytań o program: \(need.count), wydarzeń: \(events.count), czas \(Date().timeIntervalSince(t0).s1) s")
    }
}

// MARK: - Widok

struct EventsView: View {
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var lib = Library.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let live = m.events.filter { $0.start <= now && $0.end > now }
            let endToday = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
            let today = m.events.filter { $0.start > now && $0.start < endToday }
            let tomorrow = m.events.filter { $0.start >= endToday }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(spacing: 20) {
                        Text("Wydarzenia").font(.system(size: 44, weight: .heavy))
                        if m.loading { ProgressView() }
                        Spacer()
                        Button { Task { await m.refresh(force: true) } } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.buttonStyle(PillStyle())
                    }
                    .padding(.horizontal, W.marginH)
                    .focusSection()
                    if !m.info.isEmpty { Text(m.info).font(.system(size: 24)).foregroundStyle(W.textSecondary).padding(.horizontal, W.marginH) }
                    if !live.isEmpty { Shelf(title: "Trwa teraz") { ForEach(live) { e in card(e, now: now, live: true) } } }
                    if !today.isEmpty { Shelf(title: "Za chwilę / Dzisiaj") { ForEach(today.prefix(60)) { e in card(e, now: now, live: false) } } }
                    if !tomorrow.isEmpty { Shelf(title: "Jutro") { ForEach(tomorrow.prefix(60)) { e in card(e, now: now, live: false) } } }
                    if !m.loading && m.events.isEmpty && m.info.isEmpty {
                        Text("Brak wydarzeń w programie TV. Słowa kluczowe i kategorie ustawisz w przeglądarce (Centrum wydarzeń).").font(.system(size: 24)).foregroundStyle(W.textSecondary).padding(.horizontal, W.marginH)
                    }
                }
                .padding(.bottom, W.marginV)
            }
        }
        .task(id: lib.channels.count) { await m.refresh() }
    }

    /// Trwające: OK = od razu najlepsze źródło. Nadchodzące: OK = przypomnienie. Przytrzymanie OK = wybór źródła.
    private func card(_ e: LiveEvent, now: Date, live: Bool) -> some View {
        Button {
            if live { m.play(e) } else { m.toggleReminder(e) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(e.badge.uppercased()).font(.system(size: 18, weight: .heavy)).tracking(1).lineLimit(1)
                    Spacer()
                    if m.reminders[e.id] != nil { Image(systemName: "bell.fill").font(.system(size: 20)) }
                    if live { Circle().fill(W.accentRuby).frame(width: 12, height: 12) }
                }
                Text(e.title).font(.system(size: 27, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                Text("\(hm(e.start)) – \(hm(e.end))").font(.system(size: 22, weight: .medium)).monospacedDigit()
                HStack(spacing: 10) {
                    if let ch = e.channels.first {
                        if let i = ch.icon, !i.isEmpty { CachedImage(url: i, maxPixel: 120, fill: false).frame(width: 44, height: 32) }
                        Text(e.channels.count > 1 ? "\(ch.name) · \(e.channels.count) źródła" : ch.name).font(.system(size: 19)).lineLimit(1)
                    }
                }
                if live { ThinProgress(value: now.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))).frame(height: 6) }
                else { Text(m.reminders[e.id] != nil ? "Przypomnienie ustawione" : "OK – przypomnij").font(.system(size: 17)).opacity(0.7) }
            }
            .frame(width: 420, height: 236, alignment: .topLeading)
        }
        .buttonStyle(CardStyle(radius: 22, padH: 22, padV: 20, scale: 1.05))
        .contextMenu {
            ForEach(e.channels.prefix(8)) { ch in Button(ch.name) { m.play(e, ch) } }
            if !live { Button(m.reminders[e.id] != nil ? "Usuń przypomnienie" : "Przypomnij") { m.toggleReminder(e) } }
        }
    }
}

/// Baner przypomnienia w rogu ekranu (nie zabiera focusu). Przełączenie: przycisk w górnym pasku albo OK w odtwarzaczu.
struct ReminderBanner: View {
    @ObservedObject var m = EventsModel.shared
    let inPlayer: Bool
    var body: some View {
        if let r = m.due {
            HStack(spacing: 14) {
                Image(systemName: "bell.fill").foregroundStyle(W.accentRubyLight)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Za chwilę: \(r.title)").font(.system(size: 22, weight: .semibold)).lineLimit(1)
                    Text(r.chName + (inPlayer ? " · naciśnij OK, aby przełączyć" : " · przycisk z dzwonkiem w górnym pasku")).font(.system(size: 18)).foregroundStyle(W.textSecondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.78)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(W.glassSpecularBorder, lineWidth: 1))
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, W.marginH).padding(.top, inPlayer ? W.marginV + 90 : 150)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
