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
