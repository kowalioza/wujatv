import Foundation

/// Pozycja programu TV.
struct EpgItem: Hashable {
    let title: String
    let start: Date
    let end: Date
}

/// Przedrostek kraju w nazwie kanału: „PL: ”, „UK | ”, „[PL] ”, „|US| ”, „PL ★ ”, „PL • ”…
let countryPrefixPattern = #"^[\s\[\(|]*[a-z]{2,4}\s*[\]\)|:\-–—•·★✦◉▶➤┃｜]+\s*"#

/// Klucz do grupowania tych samych kanałów z różnych źródeł (zapasowe źródła, program TV, logotypy) – jak ALT.key w wersji Windows.
func altKey(_ name: String) -> String {
    var s = name.lowercased()
    if let r = s.range(of: countryPrefixPattern, options: .regularExpression) { s.removeSubrange(r) }
    for pat in [#"\b(fhd|uhd|hd|sd|4k|hevc|h265|1080p?|720p?|50fps|backup|bk|alt|vip|raw)\b"#, #"[\(\[].*?[\)\]]"#, #"[^a-z0-9ąćęłńóśźż+]+"#] {
        s = s.replacingOccurrences(of: pat, with: " ", options: .regularExpression)
    }
    return s.split(separator: " ").joined(separator: " ")
}

/// Luźniejszy klucz: bez odstępów i bez słów, które jedni dopisują, a inni nie („TVP 1” = „TVP1”, „Discovery Channel” = „Discovery”).
func looseKey(_ key: String) -> String {
    let drop: Set<String> = ["tv", "channel", "kanal", "polska", "poland", "pl", "uk", "us", "usa", "the"]
    let toks = key.split(separator: " ").map(String.init)
    let kept = toks.filter { !drop.contains($0) }
    let joined = kept.joined()
    return joined.count >= 3 ? joined : toks.joined()
}

/// Kraj kanału do doboru zewnętrznego programu TV: z identyfikatora programu („Sky.Sports.F1.uk” → uk) albo z przedrostka nazwy.
func epgCountry(name: String, epgId: String?) -> String? {
    let alias: [String: String] = ["usa": "us", "gb": "uk", "en": "uk", "eng": "uk", "pol": "pl", "ger": "de", "can": "ca", "fra": "fr", "ita": "it", "esp": "es"]
    if let e = epgId?.lowercased(), let dot = e.lastIndex(of: ".") {
        let suf = String(e[e.index(after: dot)...])
        if suf.count == 2, suf.allSatisfy({ $0 >= "a" && $0 <= "z" }) { return alias[suf] ?? suf }
    }
    let n = name.lowercased()
    if let r = n.range(of: countryPrefixPattern, options: .regularExpression) {
        let p = String(n[r].filter { $0 >= "a" && $0 <= "z" })
        if !p.isEmpty { return alias[p] ?? p }
    }
    return nil
}

// MARK: - Mecze: drużyny w tytułach (łączenie pozycji tego samego meczu w zakładce Wydarzenia)

func sportNorm(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL")).lowercased().replacingOccurrences(of: "ł", with: "l")
}

/// Do łączenia z polskim rozkładem (inne pisownie: „Bayern Monachium” / „Bayern Munich”): także pierwszy człon nazwy,
/// o ile nie jest wspólny dla kilku klubów.
func teamLoose(_ keys: [String]) -> [String] {
    let common: Set<String> = ["real", "atletico", "athletic", "sporting", "racing", "borussia", "manchester", "olympique", "union", "stade", "eintracht", "sheffield", "deportivo"]
    var out = keys
    for k in keys { if let w = k.split(separator: " ").first.map(String.init), w.count >= 5, !common.contains(w), !out.contains(w) { out.append(w) } }
    return out
}

/// słowa, które nie wyróżniają meczu (rozgrywki, dyscypliny, przymiotniki w nazwach klubów)
let matchGeneric: Set<String> = ["pilka", "nozna", "reczna", "liga", "ligi", "puchar", "pucharu", "polski", "polska", "finalu", "final", "polfinal", "mecz", "meczu",
    "kolejka", "runda", "rundy", "grupa", "grupy", "mistrzow", "europy", "konferencji", "premier", "league", "serie", "ligue", "bundesliga", "laliga", "ekstraklasa",
    "sport", "sports", "zywo", "live", "transmisja", "club", "koszykowka", "siatkowka", "hokej",
    "tenis", "women", "kobiet", "mezczyzn", "copa", "cup", "plusliga", "euroliga", "orlen", "energa", "basket", "volley", "team",
    "afc", "the", "und", "les", "los", "del", "nba", "nhl", "nfl", "ufc", "ksw", "f1"]

/// człony nazw wspólne dla wielu klubów – same nie wystarczają do uznania, że to ta sama drużyna
let matchShared: Set<String> = ["manchester", "real", "inter", "atletico", "athletic", "sporting", "racing", "borussia", "olympique", "union", "stade",
    "eintracht", "sheffield", "deportivo", "dynamo", "dinamo", "lokomotiv", "city", "united", "town", "county", "rovers", "wanderers", "hapoel", "maccabi",
    "wisla", "gornik", "gks", "lks", "polonia", "slask", "stal", "odra", "warta", "zaglebie", "ruch", "motor", "arka", "bayer", "red", "young", "new", "san", "saint"]

/// Drużyny z tytułu („Piłka nożna – Puchar Polski: Bruk-Bet Termalica – Jagiellonia Białystok”): klucze obu stron.
func matchTeams(_ title: String) -> ([String], [String])? {
    var t = sportNorm(title).replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
    if let r = t.range(of: ":", options: .backwards) { t = String(t[r.upperBound...]) }
    for sep in [" - ", " – ", " — ", " vs. ", " vs ", " v "] {
        var p = t.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // człony z samymi słowami ogólnymi to nazwa rozgrywek („Piłka nożna - Ekstraklasa - Legia - Lech”)
        if p.count > 2 { p = p.filter { !matchWords($0).isEmpty } }
        if p.count > 2 {
            // nazwa z łącznikiem rozbita odstępami („Bruk - Bet”): łączymy tam, gdzie po obu stronach są krótkie słowa
            var k = 0
            while p.count > 2, k < p.count - 1 {
                let l = p[k].split(separator: " ").last.map(String.init) ?? "", r = p[k + 1].split(separator: " ").first.map(String.init) ?? ""
                if l.count <= 5 && r.count <= 5 { p[k] = p[k] + "-" + p[k + 1]; p.remove(at: k + 1) } else { k += 1 }
            }
            if p.count > 2 { p = Array(p.suffix(2)) }
        }
        guard p.count == 2 else { continue }
        func keys(_ side: String) -> [String] {
            var k = [side]
            if side.contains("-") { k.append(side.replacingOccurrences(of: "-", with: " ")); k.append(side.replacingOccurrences(of: "-", with: "")) }
            return teamLoose(k).filter { $0.count >= 3 }
        }
        let h = keys(p[0]), a = keys(p[1])
        if !h.isEmpty && !a.isEmpty && matchWords(p[0]).count > 0 && matchWords(p[1]).count > 0 { return (h, a) }
    }
    return nil
}
/// wyróżniające słowa (co najmniej 4 litery, bez słów ogólnych)
func matchWords(_ s: String) -> Set<String> {
    Set(sportNorm(s).split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).filter { $0.count >= 3 && !$0.allSatisfy(\.isNumber) && !matchGeneric.contains($0) })
}

/// Czy dwa tytuły opisują ten sam mecz (`dt` – odstęp startów w sekundach): start do 90 min i te same drużyny
/// (po słowie z nazwy każdej strony, w dowolnej kolejności); tytuły bez drużyn – identyczne, start do 45 min.
func sameMatchTitles(_ a: String, _ b: String, dt: Double) -> Bool {
    if dt > 5400 { return false }
    if let ta = matchTeams(a), let tb = matchTeams(b) {
        func w(_ k: [String]) -> Set<String> { k.reduce(into: Set<String>()) { $0.formUnion(matchWords($1)) } }
        let (ah, aa, bh, ba) = (w(ta.0), w(ta.1), w(tb.0), w(tb.1))
        func meet(_ x: Set<String>, _ y: Set<String>) -> Bool {
            // „Bayern Monachium” / „Bayern Munich”, „Atlético Madryt” / „Atletico Madrid”: wystarczy jedno wspólne słowo
            // (albo wspólny początek dłuższych słów), ale nie człon dzielony przez kilka klubów („Manchester”, „Real”)
            func eq(_ p: String, _ q: String) -> Bool { p == q || (p.count >= 5 && q.count >= 5 && p.prefix(4) == q.prefix(4)) }
            if x.contains(where: { p in !matchShared.contains(p) && y.contains { eq(p, $0) } }) { return true }
            return !x.isEmpty && x == y
        }
        return (meet(ah, bh) && meet(aa, ba)) || (meet(ah, ba) && meet(aa, bh))
    }
    let na = sportNorm(a).filter { $0.isLetter || $0.isNumber }, nb = sportNorm(b).filter { $0.isLetter || $0.isNumber }
    return dt <= 2700 && !na.isEmpty && na == nb
}
