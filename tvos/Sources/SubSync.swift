import Foundation
import Combine

/// Jedna kwestia napisów (czasy w sekundach).
struct Cue { var start: Double; var end: Double; var text: String }

enum Srt {
    private static func time(_ s: Substring) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let sec = Double(p[2].prefix(6)) else { return nil }
        return h * 3600 + m * 60 + sec
    }

    static func parse(_ data: Data) -> [Cue] {
        var s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1250) ?? String(decoding: data, as: UTF8.self)
        s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        var out: [Cue] = []
        var cur: Cue?
        func close() {
            guard var c = cur else { return }
            cur = nil
            c.text = c.text.replacingOccurrences(of: #"<[^>]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.text.isEmpty, c.end > c.start { out.append(c) }
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if let r = line.range(of: "-->") {
                close()
                let endPart = line[r.upperBound...].trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? ""
                if let a = time(line[..<r.lowerBound]), let b = time(endPart) { cur = Cue(start: a, end: b, text: "") }
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                close()
            } else if cur != nil {
                cur!.text += (cur!.text.isEmpty ? "" : "\n") + line
            }
        }
        close()
        // numer kolejnej kwestii trafia na koniec poprzedniej (gdy brak pustego wiersza) – usuwamy samotne liczby na końcu
        out = out.map { c in
            var c = c
            var lines = c.text.split(separator: "\n").map(String.init)
            if lines.count > 1, let l = lines.last, Int(l) != nil { lines.removeLast(); c.text = lines.joined(separator: "\n") }
            return c
        }
        return out.sorted { $0.start < $1.start }
    }

    static func write(_ cues: [Cue]) -> Data {
        func t(_ x: Double) -> String {
            let ms = Int((max(0, x) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        var s = ""
        for (i, c) in cues.enumerated() { s += "\(i + 1)\n\(t(c.start)) --> \(t(c.end))\n\(c.text)\n\n" }
        return Data(s.utf8)
    }
}

/// Automatyczne dopasowanie napisów do filmu.
/// Wzorcem są napisy (w dowolnym języku), o których wiadomo, że pasują dokładnie do tego pliku wideo
/// (zgodny skrót pliku w OpenSubtitles). Polskie napisy z innego wydania są do nich dosuwane:
/// szukamy przesunięcia i zmiany tempa (różne liczby klatek: 23,976 / 24 / 25), przy których
/// momenty „ktoś mówi” w obu plikach pokrywają się najlepiej.
enum SubSync {
    struct Fix { var scale: Double; var offset: Double; var overlap: Double; var ratio: Double
        var confident: Bool { overlap >= 0.6 && ratio >= 1.3 } }

    static let scales: [Double] = [1, 25 / 23.976, 23.976 / 25, 24 / 23.976, 23.976 / 24, 25.0 / 24, 24.0 / 25]

    private static func activity(_ cues: [Cue], res: Double, scale: Double) -> [UInt8] {
        let last = (cues.map { $0.end }.max() ?? 0) * scale
        var a = [UInt8](repeating: 0, count: Int(last / res) + 2)
        for c in cues {
            let i0 = max(0, Int(c.start * scale / res)), i1 = min(a.count - 1, Int(c.end * scale / res))
            if i1 >= i0 { for i in i0...i1 { a[i] = 1 } }
        }
        return a
    }

    /// wynik[k - kLo] = liczba próbek, w których cel przesunięty o k pokrywa się z wzorcem
    private static func correlate(_ r: [UInt8], _ t: [UInt8], kLo: Int, kHi: Int) -> [Int] {
        var out = [Int](repeating: 0, count: kHi - kLo + 1)
        r.withUnsafeBufferPointer { rp in
            t.withUnsafeBufferPointer { tp in
                for k in kLo...kHi {
                    let a = max(0, -k), b = min(tp.count, rp.count - k)
                    if b <= a { continue }
                    var s = 0
                    var i = a
                    while i < b { s += Int(tp[i] & rp[i + k]); i += 1 }
                    out[k - kLo] = s
                }
            }
        }
        return out
    }

    static func align(ref: [Cue], target: [Cue]) -> Fix? {
        guard ref.count >= 30, target.count >= 30 else { return nil }
        let res = 0.5, span = 240.0
        let r = activity(ref, res: res, scale: 1)
        var best: Fix?
        for sc in scales {
            let t = activity(target, res: res, scale: sc)
            let total = t.reduce(0) { $0 + Int($1) }
            if total == 0 { continue }
            let kLo = Int(-span / res), kHi = Int(span / res)
            let c = correlate(r, t, kLo: kLo, kHi: kHi)
            guard let top = c.max(), let idx = c.firstIndex(of: top) else { continue }
            var second = 1
            for (i, v) in c.enumerated() where abs(i - idx) > Int(5 / res) && v > second { second = v }
            let f = Fix(scale: sc, offset: Double(idx + kLo) * res, overlap: Double(top) / Double(total), ratio: Double(top) / Double(second))
            if best == nil || f.overlap > best!.overlap { best = f }
        }
        guard var b = best else { return nil }
        // doprecyzowanie przesunięcia do 0,1 s
        let fine = 0.1
        let r2 = activity(ref, res: fine, scale: 1), t2 = activity(target, res: fine, scale: b.scale)
        let k0 = Int((b.offset / fine).rounded())
        let c2 = correlate(r2, t2, kLo: k0 - 12, kHi: k0 + 12)
        if let top = c2.max(), let idx = c2.firstIndex(of: top) {
            // środek płaskiego szczytu
            let same = c2.indices.filter { Double(c2[$0]) >= Double(top) * 0.995 }
            let mid = same.isEmpty ? idx : (same.first! + same.last!) / 2
            b.offset = Double(k0 - 12 + mid) * fine
        }
        return b
    }

    static func apply(_ cues: [Cue], scale: Double, offset: Double) -> [Cue] {
        cues.compactMap { c in
            let s = c.start * scale + offset, e = c.end * scale + offset
            return e > 0 ? Cue(start: max(0, s), end: e, text: c.text) : nil
        }
    }

    /// Bez wzorca: tylko kontrola, czy napisy mieszczą się w długości filmu (typowy błąd: napisy do wersji 25 kl./s).
    static func fitToDuration(_ cues: [Cue], duration: Double) -> (cues: [Cue], scale: Double) {
        guard duration > 600, let last = cues.last?.end, last > duration + 20 else { return (cues, 1) }
        for sc in [23.976 / 25, 24.0 / 25, 23.976 / 24] where last * sc <= duration + 5 { return (apply(cues, scale: sc, offset: 0), sc) }
        return (cues, 1)
    }
}

/// Wyświetlane napisy (własne rysowanie – bez wgrywania pliku do VLC). Osobny obiekt, żeby zmiana kwestii
/// nie przerysowywała całego ekranu odtwarzacza.
final class SubsDisplay: ObservableObject {
    static let shared = SubsDisplay()
    @Published var line = ""
    private(set) var cues: [Cue] = []
    private var idx = 0
    var active: Bool { !cues.isEmpty }

    func load(_ c: [Cue]) { cues = c; idx = 0; if !line.isEmpty { line = "" } }
    func clear() { cues = []; idx = 0; if !line.isEmpty { line = "" } }

    /// t – czas filmu w sekundach (już z uwzględnieniem ręcznego przesunięcia)
    func update(_ t: Double) {
        guard !cues.isEmpty else { return }
        if idx >= cues.count || cues[idx].start > t { // przewinięcie wstecz albo początek: wyszukiwanie połówkowe
            var lo = 0, hi = cues.count - 1, found = -1
            while lo <= hi { let m = (lo + hi) / 2; if cues[m].start <= t { found = m; lo = m + 1 } else { hi = m - 1 } }
            idx = max(found, 0)
        }
        while idx + 1 < cues.count && cues[idx + 1].start <= t { idx += 1 }
        let c = cues[idx]
        let now = (t >= c.start && t < c.end) ? c.text : ""
        if now != line { line = now }
    }
}
