import SwiftUI

/// Wydarzenie na żywo zebrane z programu TV; jedno wydarzenie może mieć kilka źródeł (HD / FHD / 4K / zapasowe).
struct LiveEvent: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var channels: [Channel]
    let badge: String
    /// nazwy stacji podane przez rozkład transmisji (także tych, których nie ma na liście kanałów konta)
    var stations: [String] = []
    /// stan z terminarza (np. wynik w trakcie meczu)
    var detail = ""
    /// kanały z innych kont: klucz kanału (EventsModel.ckey) → id konta
    var owners: [String: String] = [:]
    /// kanały ligi dopisane bez potwierdzenia w programie TV (mogą nadawać inny mecz)
    var unsure: Set<String> = []
}

struct EventReminder: Codable, Hashable { var id: String; var title: String; var start: Double; var chId: Int; var chName: String; var pid: String? = nil }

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
        #if os(macOS)
        timer?.tolerance = 3   // Mac na baterii: przypomnienia mają minutę zapasu – system może zgrupować wybudzenia
        #endif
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
        reminders[e.id] = EventReminder(id: e.id, title: e.title, start: e.start.timeIntervalSince1970, chId: ch.id, chName: ch.name, pid: e.owners[EventsModel.ckey(ch)])
    }

    /// przełączenie na kanał z przypomnienia
    func switchToDue() {
        guard let r = due else { return }
        due = nil
        if let pid = r.pid, pid != Store.shared.currentId {
            guard let p = Store.shared.profiles.first(where: { $0.id == pid }), let ch = Library.shared.foreignChannel(pid, r.chId) else { return }
            PlayerModel.shared.playLive(ch, in: [ch], source: PlayerModel.Alt(ch: ch, profile: p))
        } else {
            guard let ch = Library.shared.chById[r.chId] else { return }
            PlayerModel.shared.playLive(ch, in: Library.shared.chByCat[ch.catId] ?? [ch])
        }
        PlayerModel.shared.fullscreen = true
    }

    /// klucz kanału niezależny od konta (numery kanałów u różnych dostawców mogą się powtarzać)
    nonisolated static func ckey(_ c: Channel) -> String { "\(c.id)#\(c.name)" }

    /// Czy dwie pozycje opisują ten sam mecz: start w odstępie do 90 min i te same drużyny (po słowie z nazwy każdej strony,
    /// w dowolnej kolejności), a dla tytułów bez drużyn – ten sam tytuł w odstępie do 45 min.
    nonisolated static func sameMatch(_ a: LiveEvent, _ b: LiveEvent) -> Bool {
        sameMatchTitles(a.title, b.title, dt: abs(a.start.timeIntervalSince(b.start)))
    }

    /// Łączy pozycje tego samego meczu w jedno wydarzenie: pierwszeństwo ma terminarz ligi (dokładna godzina, wynik),
    /// potem pozycja z większą liczbą źródeł; źródła i stacje są sumowane.
    nonisolated static func dedupe(_ merged: inout [String: LiveEvent], _ order: inout [String]) {
        var i = 0
        while i < order.count {
            guard var a = merged[order[i]] else { order.remove(at: i); continue }
            var j = i + 1
            while j < order.count {
                guard let b = merged[order[j]] else { order.remove(at: j); continue }
                if sameMatch(a, b) {
                    let aFirst = a.id.hasPrefix("espn") != b.id.hasPrefix("espn") ? a.id.hasPrefix("espn") : a.channels.count >= b.channels.count
                    let (p, q) = aFirst ? (a, b) : (b, a)
                    var m = LiveEvent(id: p.id, title: p.title, start: p.start, end: max(p.end, q.end), channels: p.channels,
                                      badge: p.badge.hasPrefix("★") || !q.badge.hasPrefix("★") ? p.badge : q.badge, stations: p.stations,
                                      detail: p.detail.isEmpty ? q.detail : p.detail)
                    for c in q.channels where !m.channels.contains(c) { m.channels.append(c) }
                    for st in q.stations where !m.stations.contains(st) { m.stations.append(st) }
                    m.owners = p.owners.merging(q.owners) { x, _ in x }
                    m.unsure = p.unsure.union(q.unsure)
                    merged[a.id] = nil; merged[b.id] = nil
                    merged[m.id] = m
                    order[i] = m.id; order.remove(at: j)
                    a = m
                    j = i + 1   // połączone wydarzenie porównujemy jeszcze raz z pozostałymi
                } else { j += 1 }
            }
            i += 1
        }
    }
    /// nazwa konta, z którego pochodzi kanał wydarzenia (nil – bieżące konto)
    func account(_ e: LiveEvent, _ c: Channel) -> String? {
        guard let pid = e.owners[EventsModel.ckey(c)], pid != Store.shared.currentId else { return nil }
        return Store.shared.profiles.first { $0.id == pid }?.name
    }
    func label(_ e: LiveEvent, _ c: Channel) -> String {
        (account(e, c).map { "\(c.name) · konto „\($0)”" } ?? c.name) + (e.unsure.contains(EventsModel.ckey(c)) ? " · kanał ligi (niepotwierdzony)" : "")
    }
    /// nowa kolejność źródeł wydarzenia (po porównaniu) – zapamiętana także na kolejne odświeżenia listy
    private var customOrder: [String: [String]] = [:]
    func reorder(_ id: String, _ channels: [Channel]) {
        customOrder[id] = channels.map { EventsModel.ckey($0) }
        if let i = events.firstIndex(where: { $0.id == id }) { events[i].channels = applyOrder(id, events[i].channels) }
    }
    private func applyOrder(_ id: String, _ chans: [Channel]) -> [Channel] {
        guard let o = customOrder[id] else { return chans }
        let pos = Dictionary(o.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return chans.enumerated().sorted { a, b in
            let pa = pos[EventsModel.ckey(a.element)] ?? (1000 + a.offset), pb = pos[EventsModel.ckey(b.element)] ?? (1000 + b.offset)
            return pa < pb
        }.map { $0.element }
    }

    /// Źródło wydarzenia do włączenia jednym kliknięciem: pierwsze na liście (kolejność po porównaniu źródeł), chyba że
    /// niedawno nie odpowiadało albo z pomiarów ostatnich dni inne źródło tego meczu gra wyraźnie spokojniej.
    func bestSource(_ e: LiveEvent) -> Channel? {
        let cur = Store.shared.currentId ?? "-"
        func key(_ c: Channel) -> String { "\(e.owners[EventsModel.ckey(c)] ?? cur):\(c.id)" }
        let alive = e.channels.filter { !PlayerModel.failedRecently(key($0)) && !e.unsure.contains(EventsModel.ckey($0)) }
        guard let first = alive.first ?? e.channels.first else { return nil }
        if customOrder[e.id] != nil { return first }   // kolejność z porównania źródeł ma pierwszeństwo
        guard let me = SourceStats.shared.score(key(first)), me.min >= 10, me.bad >= 30 else { return first }
        var best: Channel? = nil
        var bestBad: Double = me.bad / 3
        for c in alive {
            guard let sc = SourceStats.shared.score(key(c)), sc.min >= 10, sc.bad <= bestBad else { continue }
            best = c; bestBad = sc.bad
        }
        return best ?? first
    }

    func play(_ e: LiveEvent, _ ch: Channel? = nil) {
        guard let c = ch ?? bestSource(e) else { return }
        if let pid = e.owners[EventsModel.ckey(c)], pid != Store.shared.currentId, let p = Store.shared.profiles.first(where: { $0.id == pid }) {
            // kanał z innego konta: gra przez to konto (jak zapasowe źródło), lista do przełączania – tylko on
            PlayerModel.shared.playLive(c, in: [c], source: PlayerModel.Alt(ch: c, profile: p))
        } else {
            let mine = e.channels.filter { e.owners[EventsModel.ckey($0)] == nil }
            PlayerModel.shared.playLive(c, in: mine.count > 1 ? mine : (Library.shared.chByCat[c.catId] ?? [c]))
        }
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

    /// Źródło wydarzeń: rozkład transmisji sportowych (konkretne mecze i zawody z nazwą stacji), a kanały konta są do nich
    /// dopasowywane po nazwie stacji. Gdy rozkład jest niedostępny – zapasowo program TV kanałów sportowych (jak wcześniej).
    func refresh(force: Bool = false) async {
        let store = Store.shared, lib = Library.shared
        guard store.profile != nil, !lib.channels.isEmpty, !loading else { return }
        let forKey = "\(store.currentId ?? "-")|\(lib.foreignCount)"
        if !force, schedAt.timeIntervalSinceNow > -300, schedFor == forKey { return }
        loading = true
        let t0 = Date()
        async let fxTask = SportFixtures.load()
        let rows = await SportSchedule.load()
        let fixtures = await fxTask
        if rows.isEmpty && fixtures.isEmpty {
            loading = false
            dlog("wydarzenia", "rozkład transmisji niedostępny – korzystam z programu TV kanałów sportowych")
            await refreshFromEpg(force: force)
            return
        }
        defer { loading = false }
        let hiddenCh = store.edit(store.editKey("live", "ch")).hidden
        let hiddenCats = store.edit(store.editKey("live", "cats")).hidden
        let catName = Dictionary(lib.liveCats.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func visible(_ c: Channel) -> Bool { !hiddenCats.contains(c.catId) && !hiddenCh.contains(String(c.id)) }
        func polish(_ c: Channel) -> Bool {
            let re = #"(^|[^a-z])(pl|pol|polska|poland)([^a-z]|$)"#
            return c.name.range(of: re, options: [.regularExpression, .caseInsensitive]) != nil
                || (catName[c.catId] ?? "").range(of: re, options: [.regularExpression, .caseInsensitive]) != nil
        }
        // --- źródła ze wszystkich kont: kanały pozostałych kont (bez ukrytych w edycji list tamtego konta) ---
        struct Pool { let pid: String; let index: [String: [Channel]]; let hiddenCats: Set<String>; let hiddenCh: Set<String> }
        let pools: [Pool] = lib.foreignPools.map { f in
            Pool(pid: f.profile.id, index: f.index,
                 hiddenCats: store.edits["\(f.profile.id):live:cats"]?.hidden ?? [], hiddenCh: store.edits["\(f.profile.id):live:ch"]?.hidden ?? [])
        }
        var ownerAll: [String: String] = [:]
        var foreignAll: [Channel] = []
        for p in pools {
            for l in p.index.values { for c in l where !p.hiddenCats.contains(c.catId) && !p.hiddenCh.contains(String(c.id)) { ownerAll[EventsModel.ckey(c)] = p.pid; foreignAll.append(c) } }
        }
        var poolLoose: [String: [String: [Channel]]] = [:]
        func loose(_ p: Pool) -> [String: [Channel]] {
            if let d = poolLoose[p.pid] { return d }
            var d: [String: [Channel]] = [:]
            for (key, v) in p.index { d[key.replacingOccurrences(of: " ", with: ""), default: []].append(contentsOf: v) }
            poolLoose[p.pid] = d
            return d
        }
        func isForeign(_ c: Channel) -> Bool { ownerAll[EventsModel.ckey(c)] != nil }
        var stationCache: [String: [Channel]] = [:]
        func channels(for station: String) -> [Channel] {
            if let c = stationCache[station] { return c }
            let k = altKey(station)
            var found = lib.channels(forAltKey: k)
            if found.isEmpty { found = lib.channelsLoose(k) }
            found = found.filter(visible)
            for p in pools {
                var f = p.index[k] ?? []
                if f.isEmpty { f = loose(p)[k.replacingOccurrences(of: " ", with: "")] ?? [] }
                for c in f where ownerAll[EventsModel.ckey(c)] != nil && !found.contains(c) { found.append(c) }
            }
            let pl = found.filter { isForeign($0) ? $0.name.range(of: #"(^|[^a-z])(pl|pol|polska|poland)([^a-z]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil : polish($0) }
            // najpierw polskie warianty stacji (od najlepszej jakości; przy równej jakości – z bieżącego konta),
            // potem do 4 pozostałych – do wyboru na karcie
            let byQ: (Channel, Channel) -> Bool = {
                let a = EventRules.quality($0.name), b = EventRules.quality($1.name)
                return a != b ? a > b : (!isForeign($0) && isForeign($1))
            }
            let out = pl.sorted(by: byQ) + found.filter { !pl.contains($0) }.sorted(by: byQ).prefix(4)
            stationCache[station] = out
            return out
        }
        let noRep = store.settings.evNoRepeats
        let repRe = EventRules.matcher(EventRules.repeatWords + ["sportowy wieczór", "odc."])
        let prio = EventRules.matcher(store.settings.evKeywords.filter { !EventRules.defaultKeywords.contains($0) })
        let now = Date()
        var merged: [String: LiveEvent] = [:]
        var order: [String] = []
        var skipped = 0
        for r in rows where r.end > now {
            let f = fold(r.title)
            if noRep, r.sport.lowercased().contains("magazyn") || repRe?.firstMatch(in: f, range: NSRange(location: 0, length: (f as NSString).length)) != nil { skipped += 1; continue }
            let id = f.lowercased().filter { $0.isLetter || $0.isNumber } + "@\(Int(r.start.timeIntervalSince1970 / 600))"
            let chans = channels(for: r.station)
            if var e = merged[id] {
                for c in chans where !e.channels.contains(c) { e.channels.append(c) }
                if !e.stations.contains(r.station) { e.stations.append(r.station) }
                merged[id] = e
            } else {
                var badge = SportSchedule.discipline(r.sport, title: r.title)
                if prio?.firstMatch(in: f, range: NSRange(location: 0, length: (f as NSString).length)) != nil { badge = "★ " + badge }
                merged[id] = LiveEvent(id: id, title: r.title, start: r.start, end: r.end, channels: chans, badge: badge, stations: [r.station])
                order.append(id)
            }
        }
        // --- terminarze lig (cała kolejka, także mecze bez polskiej transmisji) + kanały anglojęzyczne ---
        let english = #"(^|[^a-z])(us|usa|uk|en|eng|ca|can|au)([^a-z]|$)"#
        func isEnglish(_ c: Channel) -> Bool {
            c.name.range(of: english, options: [.regularExpression, .caseInsensitive]) != nil
                || (catName[c.catId] ?? "").range(of: english, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var byName = 0, byNet = 0, joined = 0
        let live = fixtures.filter { $0.end > now && $0.state != "post" }
        if !fixtures.isEmpty {
            for f in live {
                var chans: [Channel] = []
                var stations: [String] = []
                // 1) polska transmisja tego samego meczu z rozkładu
                if let k = order.first(where: { id in
                    guard let e = merged[id], abs(e.start.timeIntervalSince(f.start)) <= 3600 else { return false }
                    let t = SportFixtures.norm(e.title)
                    return SportFixtures.loose(f.homeKeys).contains { t.contains($0) } && SportFixtures.loose(f.awayKeys).contains { t.contains($0) }
                }), let e = merged[k] {
                    chans = e.channels; stations = e.stations
                    merged[k] = nil; order.removeAll { $0 == k }; joined += 1
                }
                // 3) stacje podane w terminarzu (ESPN, TNT, NBA TV…) – kanały anglojęzyczne o tej nazwie
                var net = false
                for b in f.networks {
                    let k = altKey(b)
                    if k.isEmpty { continue }
                    var pool = lib.channels(forAltKey: k).filter { visible($0) && isEnglish($0) }
                    for p in pools { for c in p.index[k] ?? [] where ownerAll[EventsModel.ckey(c)] != nil && c.name.range(of: english, options: [.regularExpression, .caseInsensitive]) != nil { pool.append(c) } }
                    let found = pool.sorted { EventRules.quality($0.name) > EventRules.quality($1.name) }.prefix(5)
                    if !found.isEmpty { net = true; if !stations.contains(b) { stations.append(b) } }
                    for c in found where !chans.contains(c) { chans.append(c) }
                }
                if net { byNet += 1 }
                if stations.isEmpty { stations = f.networks }
                var badge = f.league
                let ft = fold(f.title)
                if prio?.firstMatch(in: ft, range: NSRange(location: 0, length: (ft as NSString).length)) != nil { badge = "★ " + badge }
                merged[f.id] = LiveEvent(id: f.id, title: f.title, start: f.start, end: f.end, channels: chans, badge: badge, stations: stations, detail: f.detail)
                order.append(f.id)
            }
        }
        // --- jedno wydarzenie na mecz: łączenie pozycji opisujących ten sam mecz (inna pisownia, inna stacja, inna godzina startu) ---
        let before = order.count
        EventsModel.dedupe(&merged, &order)
        let dupes = before - order.count
        // --- mecze do szukania źródeł po nazwach kanałów i programie TV: terminarze lig + mecze z polskiego rozkładu ---
        var probe: [SportFixtures.Fixture] = live.filter { merged[$0.id] != nil }
        for id in order where !id.hasPrefix("espn") {
            guard let e = merged[id], e.end > now, let t = SportFixtures.teams(e.title) else { continue }
            probe.append(SportFixtures.Fixture(id: id, league: e.badge, leagueKey: "", title: e.title, homeKeys: t.0, awayKeys: t.1,
                                               start: e.start, end: e.end, state: "", detail: "", networks: []))
        }
        // kanały nazwane drużynami (kanały meczowe / klubowe / ligowe) – nazwy przeszukujemy poza głównym wątkiem
        do {
            let all = lib.channels.filter(visible) + foreignAll
            let cats = catName
            let foreignKeys = Set(ownerAll.keys)
            let pr = probe
            let hits: [String: [Channel]] = await Task.detached(priority: .userInitiated) {
                let catN = cats.mapValues { SportFixtures.norm($0) }
                // kanały innych kont: bez nazwy kategorii (numery kategorii u różnych dostawców się powtarzają)
                let names = all.map { ($0, SportFixtures.norm($0.name), foreignKeys.contains(EventsModel.ckey($0)) ? "" : (catN[$0.catId] ?? "")) }
                // indeks słów z nazw kanałów – dla każdego meczu sprawdzamy tylko kanały zawierające słowo z nazwy drużyny
                var index: [String: [Int]] = [:]
                for (i, x) in names.enumerated() {
                    for w in Set(x.1.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)) where w.count >= 4 { index[w, default: []].append(i) }
                }
                func anchor(_ k: String) -> String { k.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).max { $0.count < $1.count } ?? k }
                var out: [String: [Channel]] = [:]
                for f in pr {
                    var both: [Channel] = [], one: [Channel] = []
                    var cand = Set<Int>()
                    for k in f.homeKeys + f.awayKeys { for i in index[anchor(k)] ?? [] { cand.insert(i) } }
                    // słowo ligi porównujemy bez odstępów: „La Liga” w nazwie kanału = „laliga”
                    let lk = f.leagueKey.replacingOccurrences(of: " ", with: "")
                    for i in cand.sorted() {
                        let (c, n, cat) = names[i]
                        let h = f.homeKeys.contains { n.contains($0) }, a = f.awayKeys.contains { n.contains($0) }
                        if h && a { both.append(c) }
                        else if (h || a), !lk.isEmpty, cat.replacingOccurrences(of: " ", with: "").contains(lk) || n.replacingOccurrences(of: " ", with: "").contains(lk) { one.append(c) }
                    }
                    let l = both + one.prefix(10)
                    if !l.isEmpty { out[f.id] = Array(l.prefix(24)) }
                }
                return out
            }.value
            for (id, h) in hits {
                guard var e = merged[id] else { continue }
                byName += 1
                for c in h where !e.channels.contains(c) { e.channels.append(c) }
                merged[id] = e
            }
        }
        for f in live.prefix(4) {
            let n = (merged[f.id]?.channels ?? []).prefix(3).map { $0.name }
            dlog("wydarzenia", "przykład: \(f.league) „\(f.title)” → \(n.isEmpty ? "brak kanału" : n.joined(separator: " | "))")
        }
        dlog("wydarzenia", "terminarze lig: meczów \(live.count), połączone z polską transmisją \(joined), połączonych powtórzeń tego samego meczu \(dupes), z kanałem nazwanym drużynami \(byName), ze stacją z terminarza \(byNet)")
        // źródła znalezione wcześniej po programie TV zostają na liście do czasu ponownego sprawdzenia
        for (k, ex) in extraSrc {
            guard var e = merged[k] else { continue }
            for x in ex where !e.channels.contains(x.ch) { e.channels.append(x.ch); if !x.sure { e.unsure.insert(EventsModel.ckey(x.ch)) } }
            merged[k] = e
        }
        // oznaczenie kanałów z innych kont (odtwarzane przez tamto konto)
        for (k, var e) in merged {
            var o: [String: String] = [:]
            for c in e.channels { let ck = EventsModel.ckey(c); if let pid = ownerAll[ck] { o[ck] = pid } }
            e.owners = o; merged[k] = e
        }
        let viaOther = merged.values.filter { !$0.owners.isEmpty }.count
        for (k, var e) in merged where customOrder[k] != nil { e.channels = applyOrder(k, e.channels); merged[k] = e }
        events = order.compactMap { merged[$0] }.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.channels.isEmpty != b.channels.isEmpty { return !a.channels.isEmpty }
            return a.title < b.title
        }
        schedAt = Date(); schedFor = forKey
        let matched = events.filter { !$0.channels.isEmpty }.count
        info = ""
        dlog("wydarzenia", "rozkład transmisji: pozycji \(rows.count), pominięte magazyny/powtórki \(skipped), wydarzeń \(events.count), z dopasowanym kanałem \(matched) (ze źródłami z innych kont: \(viaOther), kont dodatkowych: \(pools.count)), czas \(Date().timeIntervalSince(t0).s1) s")
        EventsDump.set(events)
        let miss = Set(events.filter { $0.channels.isEmpty }.flatMap { $0.stations })
        if !miss.isEmpty { dlog("wydarzenia", "stacje bez odpowiednika na liście kanałów: \(miss.sorted().joined(separator: ", "))") }
        // drugi krok, już po pokazaniu listy: kanały nazwane ligą („La Liga TV”) dla meczów trwających i zaczynających się za chwilę
        let allCh = lib.channels.filter(visible) + foreignAll
        let fx = probe, own = ownerAll, cn = catName
        Task { await self.addLeagueSources(fx, all: allCh, owners: own, cats: cn) }
    }

    /// Drugi krok szukania źródeł – po programie TV, dla meczów trwających i zaczynających się w ciągu 20 minut.
    /// Po samej nazwie kanału znajdujemy tylko kanały nazwane drużynami. Tutaj sprawdzamy, co faktycznie nadają:
    ///  • kanały sportowe (wszystkich kont), których audycja w czasie meczu wymienia obie drużyny – źródło potwierdzone,
    ///  • kanały nazwane ligą („La Liga TV”, „Bundesliga 1”): wystarczy jedna z drużyn w tytule audycji,
    ///  • kanał ligi bez programu TV, gdy w tej lidze trwa akurat tylko ten jeden mecz – dopisany jako niepotwierdzony.
    private var srcEpg: [String: (at: Date, items: [EpgItem])] = [:]
    private var srcPassRunning = false
    /// źródła dopisane w tym kroku (mecz → kanały; false = niepotwierdzony) – pamiętane, żeby nie znikały przy odświeżeniu listy
    private var extraSrc: [String: [(ch: Channel, sure: Bool)]] = [:]
    private static let sportName = #"sport|dazn|bein|eleven|espn|movistar|liga|premier|canal ?\+|viaplay|tnt|setanta|arena|supersport|polsat|tsn|sky|eurosport|rmc|nba|nfl|nhl|futbol|football|calcio|soccer|match|ziggo|nova|digi|max|prime|paramount|peacock|optus|stan|sportv|tyc|win ?sports|fox|cbs|nbc|usa network"#
    /// słowo ligi szukane w nazwie kanału zapisanej bez odstępów („premier” łapałoby też „Premier Sports”)
    nonisolated static func leagueNeedle(_ key: String) -> String {
        let k = key.replacingOccurrences(of: " ", with: "")
        return ["premier": "premierleague", "champions": "championsleague", "europa": "europaleague"][k] ?? k
    }
    private func addLeagueSources(_ fixtures: [SportFixtures.Fixture], all: [Channel], owners: [String: String], cats: [String: String]) async {
        let now = Date()
        // mecze trwające i zaczynające się w ciągu godziny (program TV zwykle już wtedy podaje, kto gra)
        let act = fixtures.filter { $0.start.timeIntervalSince(now) < 3600 && $0.end > now && $0.state != "post" }
        guard !act.isEmpty, !srcPassRunning else { return }
        srcPassRunning = true
        defer { srcPassRunning = false }
        let needles = Set(act.filter { !$0.leagueKey.isEmpty }.map { EventsModel.leagueNeedle($0.leagueKey) })
        let foreign = Set(owners.keys)
        let pattern = EventsModel.sportName
        // kandydaci: (kanał, słowo ligi z nazwy albo "")
        let cands: [(Channel, String)] = await Task.detached(priority: .utility) {
            let re = try? NSRegularExpression(pattern: pattern, options: [])
            var out: [(Channel, String, Int)] = []
            for c in all {
                let n = SportFixtures.norm(c.name)
                // kanały pojedynczych meczów („… vs …”, „… @ …”) mają drużyny w nazwie – te znajduje pierwszy krok
                if n.contains(" vs ") || n.contains(" v ") || n.contains("@") { continue }
                let compact = n.replacingOccurrences(of: " ", with: "")
                let lk = needles.first { compact.contains($0) } ?? ""
                if lk.isEmpty {
                    let cat = foreign.contains(EventsModel.ckey(c)) ? "" : SportFixtures.norm(cats[c.catId] ?? "")
                    let s = n + " " + cat
                    guard re?.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil else { continue }
                }
                out.append((c, lk, (lk.isEmpty ? 0 : 100) + EventRules.quality(c.name)))
            }
            // kanały lig na początek, potem według jakości z nazwy
            return out.sorted { $0.2 > $1.2 }.prefix(6000).map { ($0.0, $0.1) }
        }.value
        guard !cands.isEmpty else { return }
        let from = (act.map { $0.start }.min() ?? now).addingTimeInterval(600), to = act.map { $0.end }.max() ?? now
        // 1) program TV z pamięci (zewnętrzne zbiory już wczytane) – bez żadnych zapytań
        var epg: [Int: [EpgItem]] = [:]
        if Store.shared.settings.extEpg {
            epg = await ExtEpg.shared.batch(cands.map { ($0.0.name, $0.0.epgId) }, from: from, to: to)
        }
        let fromMemory = epg.count
        // 2) program od dostawcy – kanały lig i kanały z identyfikatorem programu, najwyżej 64 zapytania na przebieg (pamiętane 30 min)
        let profiles = Store.shared.profiles
        var need: [(Int, String, Channel, Profile)] = []
        for (i, c) in cands.enumerated() where epg[i] == nil {
            let ck = EventsModel.ckey(c.0)
            if let e = srcEpg[ck], now.timeIntervalSince(e.at) < 1800 { if !e.items.isEmpty { epg[i] = e.items }; continue }
            guard need.count < 64, !(c.0.epgId ?? "").trimmingCharacters(in: .whitespaces).isEmpty || !c.1.isEmpty else { continue }
            guard let p = owners[ck].flatMap({ pid in profiles.first { $0.id == pid } }) ?? Store.shared.profile else { continue }
            need.append((i, ck, c.0, p))
        }
        if !need.isEmpty {
            let jobs = need
            let got: [(Int, String, [EpgItem])] = await withTaskGroup(of: (Int, String, [EpgItem]).self) { tg in
                var out: [(Int, String, [EpgItem])] = []
                var idx = 0, running = 0
                while idx < jobs.count || running > 0 {
                    while running < 4, idx < jobs.count {
                        let j = jobs[idx]; idx += 1; running += 1
                        tg.addTask { (j.0, j.1, await Xtream(p: j.3).shortEpg(j.2.id, limit: 4)) }
                    }
                    guard let r = await tg.next() else { break }
                    running -= 1
                    out.append(r)
                }
                return out
            }
            let stamp = Date()
            for (i, ck, items) in got { srcEpg[ck] = (stamp, items); if !items.isEmpty { epg[i] = items } }
            if srcEpg.count > 1500 { srcEpg = srcEpg.filter { stamp.timeIntervalSince($0.value.at) < 1800 } }
        }
        var added = 0, unsureN = 0
        let actIds = Set(act.map { $0.id })
        extraSrc = extraSrc.filter { actIds.contains($0.key) }
        for f in act {
            guard let i = events.firstIndex(where: { $0.id == f.id }) else { continue }
            let lk = f.leagueKey.isEmpty ? "" : EventsModel.leagueNeedle(f.leagueKey)
            let home = SportFixtures.loose(f.homeKeys), away = SportFixtures.loose(f.awayKeys)
            let alone = act.filter { $0.leagueKey == f.leagueKey && $0.start < f.end && $0.end > f.start }.count == 1
            var e = events[i]
            // liczymy od nowa: bez źródeł dopisanych poprzednio w tym kroku
            let prev = Set((extraSrc[f.id] ?? []).map { EventsModel.ckey($0.ch) })
            if !prev.isEmpty { e.channels.removeAll { prev.contains(EventsModel.ckey($0)) }; e.unsure = [] }
            var extra: [(ch: Channel, sure: Bool)] = []
            var sureN = 0, maybeN = 0
            for (ci, c) in cands.enumerated() where !e.channels.contains(c.0) {
                let league = !lk.isEmpty && c.1 == lk
                let items = (epg[ci] ?? []).filter { $0.start < f.end && $0.end > f.start.addingTimeInterval(600) }
                // obie drużyny w tytule jednej audycji; na kanale ligi wystarczy jedna
                let hit = items.contains { it in
                    let t = SportFixtures.norm(it.title)
                    let h = home.contains { t.contains($0) }, a = away.contains { t.contains($0) }
                    return (h && a) || (league && (h || a))
                }
                if hit { if sureN < 14 { extra.append((c.0, true)); sureN += 1 } }
                else if league && items.isEmpty && alone && maybeN < 6 { extra.append((c.0, false)); maybeN += 1 }
            }
            // potwierdzone przed niepotwierdzonymi
            extra = extra.filter { $0.sure } + extra.filter { !$0.sure }
            extraSrc[f.id] = extra.isEmpty ? nil : extra
            if extra.isEmpty && prev.isEmpty { continue }
            for (c, sure) in extra {
                let ck = EventsModel.ckey(c)
                e.channels.append(c); added += 1
                if !sure { e.unsure.insert(ck); unsureN += 1 }
                if let pid = owners[ck] { e.owners[ck] = pid }
            }
            e.channels = applyOrder(e.id, e.channels)
            events[i] = e
        }
        EventsDump.set(events)
        dlog("wydarzenia", "źródła z programu TV: mecze trwające/za chwilę \(act.count), sprawdzonych kanałów \(cands.count) (program z pamięci: \(fromMemory), zapytań do dostawców: \(need.count)), dopisanych źródeł \(added) (potwierdzone: \(added - unsureN), kanały lig bez programu: \(unsureN))")
    }
    private var schedAt = Date.distantPast
    private var schedFor = ""

    private func refreshFromEpg(force: Bool) async {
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

#if os(tvOS)
struct EventsView: View {
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var lib = Library.shared
    @State private var pick: LiveEvent?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let live = m.events.filter { $0.start <= now && $0.end > now }
            let endToday = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
            let today = m.events.filter { $0.start > now && $0.start < endToday }
            let tomorrow = m.events.filter { $0.start >= endToday }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 22) {
                        Text("Wydarzenia").font(TVFont.screen).foregroundStyle(TV.text)
                        if m.loading { ProgressView() }
                        Spacer()
                        Button { Task { await m.refresh(force: true) } } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.buttonStyle(TVButtonStyle(size: 24))
                    }
                    .padding(.horizontal, TV.marginH)
                    .focusSection()
                    if !m.info.isEmpty { Text(m.info).font(.system(size: 24)).foregroundStyle(TV.text2).padding(.horizontal, TV.marginH) }
                    if !live.isEmpty { section("Trwa teraz", live, now: now, live: true) }
                    if !today.isEmpty { section("Dzisiaj", Array(today.prefix(60)), now: now, live: false) }
                    if !tomorrow.isEmpty { section("Jutro", Array(tomorrow.prefix(60)), now: now, live: false) }
                    if !m.loading && m.events.isEmpty && m.info.isEmpty {
                        TVEmpty(icon: "sportscourt", text: "Brak wydarzeń w programie TV.\nSłowa kluczowe i kategorie ustawisz w przeglądarce (Centrum wydarzeń).")
                    }
                }
                .padding(.bottom, TV.marginV)
            }
        }
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await m.refresh() }
        // wybór kanału, z którego oglądać wydarzenie (pierwszy na liście = najlepsze dopasowanie)
        .fullScreenCover(item: $pick) { e in EventSourcesView(event: e) { pick = nil } }
    }

    private func section(_ title: String, _ list: [LiveEvent], now: Date, live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(TVFont.section).foregroundStyle(TV.text).padding(.horizontal, TV.marginH).padding(.top, 12)
            LazyVStack(spacing: 14) {
                ForEach(list) { e in card(e, now: now, live: live) }
            }
            .padding(.horizontal, TV.marginH)
        }
        .focusSection()
    }

    /// Trwające: OK = wybór kanału (gdy jest ich kilka). Nadchodzące: OK = przypomnienie. Przytrzymanie OK = wybór źródła.
    private func card(_ e: LiveEvent, now: Date, live: Bool) -> some View {
        let reminded = m.reminders[e.id] != nil
        return Button {
            if e.channels.isEmpty { return }
            if live { if e.channels.count > 1 { pick = e } else { m.play(e) } } else { m.toggleReminder(e) }
        } label: {
            HStack(spacing: 30) {
                Group {
                    if live { TVLiveBadge(size: 20) }
                    else { Text(hm(e.start)).font(.system(size: 32, weight: .semibold)).monospacedDigit() }
                }
                .frame(width: 190, alignment: .leading)
                Group {
                    if let ch = e.channels.first { Logo(url: ch.icon, name: ch.name, inset: 0.08).frame(width: 150, height: 66) }
                    else { Image(systemName: "tv.slash").font(.system(size: 30)).foregroundStyle(.secondary).frame(width: 150, height: 66) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(e.title).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                    Text(subline(e)).font(.system(size: 25)).foregroundStyle(.secondary).lineLimit(1)
                    if live { TVProgressBar(value: now.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start)), height: 4).frame(maxWidth: 520).padding(.top, 4) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !e.channels.isEmpty {
                    HStack(spacing: 12) {
                        if live {
                            Text(e.channels.count > 1 ? plSources(e.channels.count) : "Oglądaj")
                            Image(systemName: "chevron.right").font(.system(size: 22, weight: .bold))
                        } else {
                            Image(systemName: reminded ? "bell.fill" : "bell")
                            Text(reminded ? "Przypomnienie ustawione" : "Przypomnij")
                        }
                    }
                    .font(.system(size: 26, weight: .medium))
                    .modifier(GoldUnlessFocused())
                }
            }
            .frame(minHeight: 84)
            .opacity(e.channels.isEmpty ? 0.5 : 1)
        }
        .buttonStyle(TVRowStyle(radius: 20, padH: 34, padV: 16, separator: false, idleFill: TV.card))
        .contextMenu {
            ForEach(Array(e.channels.prefix(14).enumerated()), id: \.offset) { _, ch in Button(m.label(e, ch)) { m.play(e, ch) } }
            if !live { Button(reminded ? "Usuń przypomnienie" : "Przypomnij") { m.toggleReminder(e) } }
        }
    }

    /// dyscyplina • stacja (• szczegóły z terminarza, np. wynik) – brak kanału na liście jest opisany wprost
    private func subline(_ e: LiveEvent) -> String {
        var p: [String] = []
        if !e.badge.isEmpty { p.append(e.badge) }
        if let ch = e.channels.first { p.append(ch.name) }
        else { p.append(e.stations.isEmpty ? "brak transmisji na liście kanałów" : "\(e.stations.prefix(3).joined(separator: ", ")) – brak na liście kanałów") }
        if !e.detail.isEmpty { p.append(e.detail) }
        if e.start > Date() || e.end <= Date() { p.append("\(hm(e.start)) – \(hm(e.end))") }
        return p.joined(separator: "   •   ")
    }
}

/// Złoty tekst wiersza; przy fokusie (białe tło) – ciemny.
private struct GoldUnlessFocused: ViewModifier {
    @Environment(\.isFocused) private var focused
    func body(content: Content) -> some View { content.foregroundStyle(focused ? TV.focusText : TV.gold) }
}

/// Baner przypomnienia w rogu ekranu (nie zabiera focusu). Przełączenie: przycisk w górnym pasku albo OK w odtwarzaczu.
struct ReminderBanner: View {
    @ObservedObject var m = EventsModel.shared
    let inPlayer: Bool
    var body: some View {
        if let r = m.due {
            HStack(spacing: 18) {
                Image(systemName: "bell.fill").font(.system(size: 30)).foregroundStyle(TV.gold)
                    .frame(width: 60, height: 60).background(Circle().fill(TV.gold.opacity(0.14)))
                VStack(alignment: .leading, spacing: 4) {
                    TVEyebrow("Za chwilę  ·  \(hm(Date(timeIntervalSince1970: r.start)))")
                    Text(r.title).font(.system(size: 26, weight: .semibold)).foregroundStyle(TV.text).lineLimit(1)
                    HStack(spacing: 10) {
                        Text(r.chName).foregroundStyle(TV.text2).lineLimit(1)
                        if inPlayer { TVHint(.ok, "Przełącz") } else { Text("· przycisk z dzwonkiem w górnym pasku").foregroundStyle(TV.text2).lineLimit(1) }
                    }
                    .font(.system(size: 21))
                }
            }
            .padding(.horizontal, 26).padding(.vertical, 18)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(TV.sheet.opacity(0.95)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(TV.gold.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 26, y: 12)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, TV.marginH).padding(.top, inPlayer ? TV.marginV + 90 : 150)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
#endif

// MARK: - Rozkład transmisji sportowych

/// Rozkład transmisji sportowych na żywo w polskich stacjach (strona „Sport na żywo w telewizji” serwisu
/// programtv.naziemna.info): konkretne mecze i zawody z godziną, dyscypliną i nazwą stacji. To zwykła strona
/// internetowa, nie oficjalne API – gdy zmieni budowę, aplikacja wraca do programu TV kanałów sportowych.
enum SportSchedule {
    struct Row { let title: String; let sport: String; let station: String; let start: Date; let end: Date }
    private static var cache: (at: Date, rows: [Row])?
    private static let lock = NSLock()

    static func load() async -> [Row] {
        if let c = cached(), Date().timeIntervalSince(c.at) < 240 { return c.rows }
        async let a = page("d-dzi%C5%9B")
        async let b = page("d-jutro")
        let rows = joinHalves(await a + b)
        if !rows.isEmpty { store(rows) }
        return rows
    }
    private static func cached() -> (at: Date, rows: [Row])? { lock.lock(); defer { lock.unlock() }; return cache }
    private static func store(_ r: [Row]) { lock.lock(); cache = (Date(), r); lock.unlock() }

    /// „(1 poł.)” i „(2 poł.)” tej samej transmisji w tej samej stacji łączymy w jedną pozycję.
    private static func joinHalves(_ rows: [Row]) -> [Row] {
        var out: [Row] = []
        var last: [String: Int] = [:]
        for r in rows.sorted(by: { $0.start < $1.start }) {
            let t = r.title.replacingOccurrences(of: #"\s*\((1|2|I|II)\s*po[łl]\.?\)|\s*\(#\d+\)"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let k = t + "|" + r.station
            if let i = last[k], r.start.timeIntervalSince(out[i].end) < 1800, r.start >= out[i].start {
                out[i] = Row(title: t, sport: out[i].sport.isEmpty ? r.sport : out[i].sport, station: r.station, start: out[i].start, end: max(out[i].end, r.end))
            } else {
                last[k] = out.count
                out.append(Row(title: t, sport: r.sport, station: r.station, start: r.start, end: r.end))
            }
        }
        return out
    }

    private static func page(_ day: String) async -> [Row] {
        guard let u = URL(string: "https://programtv.naziemna.info/program/sportnazywo/" + day) else { return [] }
        var r = URLRequest(url: u); r.timeoutInterval = 12
        r.setValue("Mozilla/5.0 (AppleTV; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) WujaTV", forHTTPHeaderField: "User-Agent")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, let html = String(data: d, encoding: .utf8) else { return [] }
        return await Task.detached(priority: .utility) { parse(html, now: Date()) }.value
    }

    private static func first(_ pattern: String, _ s: String, groups: Int) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (1...groups).map { m.range(at: $0).location == NSNotFound ? "" : (s as NSString).substring(with: m.range(at: $0)) }
    }
    private static func unescape(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(_ html: String, now: Date) -> [Row] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Warsaw") ?? .current
        let today = cal.startOfDay(for: now)
        var day: Date? = nil            // nil = sekcja „Trwające” (bez daty w nagłówku)
        var ongoing = true
        var out: [Row] = []
        for part in html.components(separatedBy: "<div class=\"card-body p-3 m-0") {
            if let h = first(#"<h3 class="card-title">(.*?)</h3>"#, part, groups: 1)?.first {
                if let d = first(#"(\d{4})-(\d{2})-(\d{2})"#, h, groups: 3), let y = Int(d[0]), let mo = Int(d[1]), let dd = Int(d[2]) {
                    day = cal.date(from: DateComponents(year: y, month: mo, day: dd)); ongoing = false
                } else { day = nil; ongoing = true }
            }
            guard let t = first(#"text-monospace">(\d{2}):(\d{2})-(\d{2}):(\d{2})<"#, part, groups: 4),
                  let ti = first(#"<span><b>(.*?)</b></span>\s*(?:\(([^)]*)\))?"#, part, groups: 2),
                  let st = first(#"/program/stacja/[^"]*">\s*([^<]+?)\s*<"#, part, groups: 1)?.first,
                  let h1 = Int(t[0]), let m1 = Int(t[1]), let h2 = Int(t[2]), let m2 = Int(t[3]) else { continue }
            let base = day ?? today
            guard var start = cal.date(byAdding: .minute, value: h1 * 60 + m1, to: base), var end = cal.date(byAdding: .minute, value: h2 * 60 + m2, to: base) else { continue }
            if end <= start { end = end.addingTimeInterval(86400) }
            if ongoing, start > now.addingTimeInterval(300) { start = start.addingTimeInterval(-86400); end = end.addingTimeInterval(-86400) }   // zaczęło się wczoraj
            let title = unescape(ti[0])
            if title.isEmpty { continue }
            out.append(Row(title: title, sport: unescape(ti[1]), station: unescape(st), start: start, end: end))
        }
        return out
    }

    /// plakietka dyscypliny: z nawiasu przy tytule, a gdy go brak – z samego tytułu
    static func discipline(_ sport: String, title: String) -> String {
        let s = sport.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty, s.lowercased() != "sport" { return s.prefix(1).uppercased() + s.dropFirst() }
        let f = fold(title).lowercased().replacingOccurrences(of: "ł", with: "l")
        for (k, v) in [("pilka nozna", "Piłka nożna"), ("laliga", "Piłka nożna"), ("serie a", "Piłka nożna"), ("premier league", "Piłka nożna"), ("bundesliga", "Piłka nożna"), ("ekstraklasa", "Piłka nożna"),
                       ("liga mistrzow", "Piłka nożna"), ("liga europy", "Piłka nożna"), ("ligue 1", "Piłka nożna"), ("koszykowka", "Koszykówka"), ("nba", "Koszykówka"), ("euroliga", "Koszykówka"),
                       ("siatkowka", "Siatkówka"), ("plusliga", "Siatkówka"), ("pilka reczna", "Piłka ręczna"), ("tenis", "Tenis"), ("hokej", "Hokej"), ("nhl", "Hokej"),
                       ("formula 1", "Formuła 1"), ("zuzel", "Żużel"), ("skoki", "Skoki narciarskie"), ("ufc", "MMA"), ("ksw", "MMA"), ("boks", "Boks"), ("snooker", "Snooker")] where f.contains(k) { return v }
        return "Sport"
    }
}

// MARK: - Terminarze lig

/// Terminarze i stan meczów z publicznego serwisu wyników ESPN (bez klucza; to nieoficjalnie udostępniany adres).
/// Dają całą kolejkę – także mecze, których nie pokazuje polska telewizja – oraz wynik w trakcie spotkania.
enum SportFixtures {
    struct Fixture: Sendable {
        let id: String; let league: String; let leagueKey: String; let title: String
        let homeKeys: [String]; let awayKeys: [String]
        let start: Date; let end: Date; let state: String; let detail: String; let networks: [String]
    }
    /// (ścieżka, nazwa na plakietce, słowo ligi w nazwach kanałów, długość w godzinach, liga z USA – mecze po północy naszego czasu)
    static let leagues: [(String, String, String, Double, Bool)] = [
        ("basketball/nba", "NBA", "nba", 2.5, true), ("basketball/euroleague", "Euroliga", "euroleague", 2.2, false),
        ("hockey/nhl", "NHL", "nhl", 2.8, true), ("football/nfl", "NFL", "nfl", 3.4, true),
        ("soccer/uefa.champions", "Liga Mistrzów", "champions", 2.1, false), ("soccer/uefa.europa", "Liga Europy", "europa", 2.1, false),
        ("soccer/eng.1", "Premier League", "premier", 2.1, false), ("soccer/esp.1", "La Liga", "laliga", 2.1, false),
        ("soccer/ita.1", "Serie A", "serie a", 2.1, false), ("soccer/ger.1", "Bundesliga", "bundesliga", 2.1, false), ("soccer/fra.1", "Ligue 1", "ligue 1", 2.1, false)
    ]
    private static var cache: (at: Date, rows: [Fixture])?
    private static let lock = NSLock()
    private static func cached() -> (at: Date, rows: [Fixture])? { lock.lock(); defer { lock.unlock() }; return cache }
    private static func store(_ r: [Fixture]) { lock.lock(); cache = (Date(), r); lock.unlock() }

    /// Do łączenia z polskim rozkładem (inne pisownie: „Bayern Monachium” / „Bayern Munich”): także pierwszy człon nazwy,
    /// o ile nie jest wspólny dla kilku klubów.
    static func loose(_ keys: [String]) -> [String] { teamLoose(keys) }
    static func norm(_ s: String) -> String { sportNorm(s) }

    static func teams(_ title: String) -> ([String], [String])? { matchTeams(title) }
    static func words(_ s: String) -> Set<String> { matchWords(s) }

    static func load() async -> [Fixture] {
        if let c = cached(), Date().timeIntervalSince(c.at) < 240 { return c.rows }
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd"; df.timeZone = TimeZone(identifier: "Europe/Warsaw")
        let now = Date()
        var jobs: [(Int, String)] = []
        for (i, l) in leagues.enumerated() {
            for d in (l.4 ? [-1, 0, 1] : [0, 1]) { jobs.append((i, df.string(from: now.addingTimeInterval(Double(d) * 86400)))) }
        }
        let rows: [Fixture] = await withTaskGroup(of: [Fixture].self, returning: [Fixture].self) { tg in
            var out: [Fixture] = []
            var idx = 0, running = 0
            while idx < jobs.count || running > 0 {
                while running < 6, idx < jobs.count { let j = jobs[idx]; idx += 1; running += 1; tg.addTask { await day(j.0, j.1) } }
                guard let r = await tg.next() else { break }
                running -= 1
                out += r
            }
            return out
        }
        var seen = Set<String>()
        let cal = Calendar.current
        let horizon = (cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(172800))
        let uniq = rows.filter { $0.start < horizon && seen.insert($0.id).inserted }
        if !uniq.isEmpty { store(uniq) }
        return uniq
    }

    private static let iso: DateFormatter = { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TimeZone(identifier: "UTC"); d.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return d }()

    private static func keys(_ team: [String: Any]) -> [String] {
        var k: [String] = []
        for f in ["shortDisplayName", "displayName", "name"] { if let v = team[f] as? String { let n = norm(v); if n.count >= 4, !k.contains(n) { k.append(n) } } }
        return k
    }

    private static func day(_ li: Int, _ date: String) async -> [Fixture] {
        let l = leagues[li]
        guard let u = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(l.0)/scoreboard?dates=\(date)") else { return [] }
        var r = URLRequest(url: u); r.timeoutInterval = 12
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let evs = o["events"] as? [[String: Any]] else { return [] }
        return evs.compactMap { e in
            guard let id = e["id"] as? String, let ds = e["date"] as? String, let start = iso.date(from: ds),
                  let comp = (e["competitions"] as? [[String: Any]])?.first, let cs = comp["competitors"] as? [[String: Any]], cs.count == 2 else { return nil }
            let home = cs.first { ($0["homeAway"] as? String) == "home" } ?? cs[0], away = cs.first { ($0["homeAway"] as? String) == "away" } ?? cs[1]
            guard let ht = home["team"] as? [String: Any], let at = away["team"] as? [String: Any],
                  let hn = ht["displayName"] as? String, let an = at["displayName"] as? String else { return nil }
            let type = (e["status"] as? [String: Any])?["type"] as? [String: Any] ?? [:]
            let state = type["state"] as? String ?? "pre"
            var detail = ""
            if state == "in" { detail = "\(home["score"] as? String ?? "")–\(away["score"] as? String ?? "") · \(type["shortDetail"] as? String ?? "trwa")" }
            let nets = ((comp["broadcasts"] as? [[String: Any]]) ?? []).flatMap { $0["names"] as? [String] ?? [] }
                .filter { n in !["+", "dazn", "prime", "peacock", "league pass", "max", "paramount", "apple"].contains { n.lowercased().contains($0) } }
            return Fixture(id: "espn" + id, league: l.1, leagueKey: l.2, title: "\(hn) – \(an)", homeKeys: keys(ht), awayKeys: keys(at),
                           start: start, end: start.addingTimeInterval(l.3 * 3600), state: state, detail: detail, networks: nets)
        }
    }
}

/// Lista wydarzeń z przypisanymi źródłami – do podejrzenia na stronie diagnostycznej (/wydarzenia.txt).
enum EventsDump {
    private static let lock = NSLock()
    private static var text = "Lista wydarzeń nie była jeszcze wczytana.\n"
    static func set(_ events: [LiveEvent]) {
        let df = DateFormatter(); df.dateFormat = "dd.MM HH:mm"; df.timeZone = TimeZone(identifier: "Europe/Warsaw")
        var t = "Wydarzenia: \(events.count) (stan na \(df.string(from: Date())))\n\n"
        for e in events {
            t += "\(df.string(from: e.start))  [\(e.badge)] \(e.title)\(e.detail.isEmpty ? "" : "  (\(e.detail))")  id=\(e.id)\n"
            if !e.stations.isEmpty { t += "    stacje z rozkładu: \(e.stations.joined(separator: ", "))\n" }
            if e.channels.isEmpty { t += "    BRAK ŹRÓDŁA\n" }
            for c in e.channels { t += "    – \(c.name)\(e.owners[EventsModel.ckey(c)] != nil ? "  (inne konto)" : "")\(e.unsure.contains(EventsModel.ckey(c)) ? "  (niepotwierdzony)" : "")\n" }
        }
        lock.lock(); text = t; lock.unlock()
    }
    static func get() -> String { lock.lock(); defer { lock.unlock() }; return text }
}
