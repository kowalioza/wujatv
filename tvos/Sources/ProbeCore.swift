import Foundation
import CoreGraphics
import Vision

/// Porównanie źródeł tego samego meczu – część bez zależności od aplikacji (sprawdzana testem przy każdym budowaniu).
///
/// Zasada pomiaru opóźnienia: na ekranie meczu jest zegar gry („67:12”). Aplikacja łączy się ze źródłem na kilka sekund,
/// odczytuje zegar z klatki obrazu i wie, o której godzinie (na zegarze urządzenia) ta klatka była najświeższym obrazem,
/// jaki źródło potrafi dostarczyć. Różnica „godzina urządzenia − zegar meczu” jest dla każdego źródła stała; źródło,
/// u którego jest najmniejsza, pokazuje mecz najwcześniej. Nie jest do tego potrzebny żaden zewnętrzny serwis z wynikami
/// (te odświeżają się co kilkanaście–kilkadziesiąt sekund, czyli zbyt rzadko, żeby mierzyć nimi sekundy).
enum NalTools {
    static func split(_ b: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0, start = -1
        let n = b.count
        func close(_ to: Int) {
            guard start >= 0 else { return }
            var e = to
            while e > start && b[e - 1] == 0 { e -= 1 }
            if e > start { out.append(Array(b[start..<e])) }
        }
        while i + 3 <= n {
            if b[i + 2] > 1 { i += 3; continue }
            if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 { close(i); start = i + 3; i += 3 } else { i += 1 }
        }
        close(n)
        return out
    }

    /// slice_type z nagłówka plastra H.264 (2 i 7 = I)
    static func isISlice(_ n: [UInt8]) -> Bool {
        var bit = 8
        func u() -> Int? { guard bit / 8 < min(n.count, 12) else { return nil }; let v = Int(n[bit / 8] >> (7 - UInt8(bit % 8))) & 1; bit += 1; return v }
        func ue() -> Int? {
            var z = 0
            while true { guard let b = u() else { return nil }; if b == 1 { break }; z += 1; if z > 20 { return nil } }
            var v = 0
            for _ in 0..<z { guard let b = u() else { return nil }; v = (v << 1) | b }
            return (1 << z) - 1 + v
        }
        guard ue() != nil, let t = ue() else { return false }
        return t % 5 == 2
    }
}

/// różnica czasów obrazu a − b w sekundach (z przejściem licznika 33-bitowego)
func ptsSeconds(_ a: Int64, _ b: Int64) -> Double {
    var d = a - b
    if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
    return Double(d) / 90000
}

/// Lekki rozbiór strumienia TS: czasy obrazu, liczba klatek i ostatnie klatki kluczowe (do odczytu zegara meczu).
final class ProbeDemux {
    struct Key { let nals: [[UInt8]]; let pts: Int64; let hevc: Bool }
    private var carry = [UInt8]()
    private var pmtPid = -1, videoPid = -1
    private(set) var videoType: UInt8 = 0
    private var au = [UInt8](), auPts: Int64 = -1, auOpen = false, auRai = false
    private(set) var frames = 0
    private(set) var firstPts: Int64 = -1
    /// najpóźniejszy czas obrazu, jaki dotąd przyszedł
    private(set) var lastPts: Int64 = -1
    private(set) var bytes = 0
    private(set) var keys: [Key] = []
    /// zbierać klatki kluczowe do dekodowania (pomiar jakości); wyłączone, gdy potrzebne są tylko czasy i skróty klatek
    var collectKeys = true
    /// Skróty klatek: do sprawdzenia, czy dwa źródła nadają ten sam zakodowany strumień (wtedy klatki są identyczne co do
    /// bajta) i o ile jedno jest przesunięte względem drugiego. `at` – chwila odebrania klatki.
    var hashing = false
    private(set) var hashes: [(h: UInt64, pts: Int64, at: Double)] = []
    private(set) var hashTotal = 0
    private func hashAU() {
        guard hashing, auOpen, auPts >= 0, au.count >= 64 else { return }
        var h: UInt64 = 0xcbf29ce484222325
        let n = min(au.count, 2048)
        var i = 0
        while i < n { h = (h ^ UInt64(au[i])) &* 0x100000001b3; i += 1 }
        hashes.append((h, auPts, Date().timeIntervalSince1970)); hashTotal += 1
        if hashes.count > 3600 { hashes.removeFirst(600) }
    }

    func feed(_ d: Data) {
        bytes += d.count
        carry.append(contentsOf: d)
        var pos = 0
        let n = carry.count
        while pos + 188 <= n {
            if carry[pos] != 0x47 { pos += 1; continue }
            packet(pos)
            pos += 188
        }
        if pos > 0 { carry.removeFirst(pos) }
    }

    private func packet(_ p: Int) {
        let b1 = carry[p + 1], b3 = carry[p + 3]
        let pusi = b1 & 0x40 != 0
        let pid = (Int(b1 & 0x1F) << 8) | Int(carry[p + 2])
        let afc = (b3 >> 4) & 3
        let end = p + 188
        var off = p + 4
        var rai = false
        if afc & 2 != 0 {
            let l = Int(carry[p + 4])
            if l > 0 { rai = carry[p + 5] & 0x40 != 0 }
            off += 1 + l
        }
        guard afc & 1 != 0, off < end else { return }
        if pid == 0 && pusi && pmtPid < 0 {
            let s = off + 1 + Int(carry[off])
            guard s + 12 <= end else { return }
            let slen = (Int(carry[s + 1] & 0x0F) << 8) | Int(carry[s + 2])
            let send = min(end, s + 3 + slen - 4)
            var j = s + 8
            while j + 4 <= send {
                if (Int(carry[j]) << 8) | Int(carry[j + 1]) != 0 { pmtPid = (Int(carry[j + 2] & 0x1F) << 8) | Int(carry[j + 3]); break }
                j += 4
            }
        } else if pid == pmtPid && pusi && videoPid < 0 {
            let s = off + 1 + Int(carry[off])
            guard s + 12 <= end else { return }
            let slen = (Int(carry[s + 1] & 0x0F) << 8) | Int(carry[s + 2])
            let send = min(end, s + 3 + slen - 4)
            var j = s + 12 + ((Int(carry[s + 10] & 0x0F) << 8) | Int(carry[s + 11]))
            while j + 5 <= send {
                let st = carry[j]
                if st == 0x1B || st == 0x24 { videoPid = (Int(carry[j + 1] & 0x1F) << 8) | Int(carry[j + 2]); videoType = st; break }
                j += 5 + ((Int(carry[j + 3] & 0x0F) << 8) | Int(carry[j + 4]))
            }
        } else if videoPid >= 0 && pid == videoPid {
            if pusi {
                hashAU()
                if collectKeys { closeAU() }
                au.removeAll(keepingCapacity: true); auPts = -1; auRai = rai; auOpen = true
                if off + 9 <= end, carry[off] == 0, carry[off + 1] == 0, carry[off + 2] == 1 {
                    let flags = carry[off + 7]
                    if flags & 0x80 != 0, off + 14 <= end {
                        var v: Int64 = (Int64(carry[off + 9] >> 1) & 7) << 30
                        v |= Int64(carry[off + 10]) << 22
                        v |= Int64(carry[off + 11] >> 1) << 15
                        v |= Int64(carry[off + 12]) << 7
                        v |= Int64(carry[off + 13] >> 1)
                        auPts = v
                    }
                    off += 9 + Int(carry[off + 8])
                }
                if auPts >= 0 {
                    frames += 1
                    if firstPts < 0 { firstPts = auPts }
                    if lastPts < 0 || ptsSeconds(auPts, lastPts) > 0 { lastPts = auPts }
                }
            }
            if auOpen, off < end, au.count < 6_000_000 { au.append(contentsOf: carry[off..<end]) }
        }
    }

    /// Zamknięta klatka: jeśli kluczowa (zestaw parametrów + obraz typu I) – zapamiętujemy ją; zostaje 6 ostatnich.
    private func closeAU() {
        guard auOpen, auPts >= 0, au.count > 2000 else { return }
        let hevc = videoType == 0x24
        // szybkie odrzucenie zwykłych klatek: klatka kluczowa ma na początku zestaw parametrów (SPS)
        var maybe = auRai
        if !maybe {
            let lim = min(au.count - 4, 700)
            var i = 0
            while i < lim {
                if au[i] == 0 && au[i + 1] == 0 && au[i + 2] == 1 {
                    let h = au[i + 3]
                    let t = hevc ? (h >> 1) & 0x3F : h & 0x1F
                    if hevc ? (t == 32 || t == 33) : (t == 7) { maybe = true; break }
                    i += 3
                } else { i += 1 }
            }
        }
        guard maybe else { return }
        let nals = NalTools.split(au)
        var hasSPS = false, hasPPS = false, hasVPS = false, key = false
        for n in nals {
            guard let h = n.first else { continue }
            if hevc {
                let t = (h >> 1) & 0x3F
                if t == 32 { hasVPS = true } else if t == 33 { hasSPS = true } else if t == 34 { hasPPS = true } else if (16...21).contains(t) { key = true }
            } else {
                let t = h & 0x1F
                if t == 7 { hasSPS = true } else if t == 8 { hasPPS = true } else if t == 5 { key = true }
                else if t == 1, !key, n.count > 2, NalTools.isISlice(n) { key = true }
            }
        }
        guard key, hasSPS, hasPPS, !hevc || hasVPS else { return }
        keys.append(Key(nals: nals, pts: auPts, hevc: hevc))
        if keys.count > 6 { keys.removeFirst() }
    }
}

/// „Świeżość” źródła: najmniejsza zaobserwowana różnica (godzina urządzenia − czas obrazu). Stary obraz z początkowej
/// porcji od serwera daje dużą różnicę, najświeższy – najmniejszą; gdy przez 2,5 s nie udaje się jej poprawić,
/// pomiar można zakończyć.
struct EdgeEstimator {
    private(set) var best = Double.greatestFiniteMagnitude
    private var improvedAt = 0.0
    private var startedAt = -1.0
    private var lastAt = 0.0
    /// najdłuższa przerwa między porcjami danych (źródła nadające „paczkami” co kilka sekund)
    private(set) var maxGap = 0.0
    mutating func add(wall: Double, pts: Int64) {
        if startedAt < 0 { startedAt = wall; improvedAt = wall } else { maxGap = max(maxGap, wall - lastAt) }
        lastAt = wall
        let d = wall - Double(pts) / 90000
        if d < best - 0.25 { best = d; improvedAt = wall } else if d < best { best = d }
    }
    /// Źródło nadające paczkami jest „najświeższe” tylko tuż po paczce – czekamy wtedy na kolejne paczki.
    func settled(at wall: Double) -> Bool { startedAt >= 0 && wall - startedAt >= 3.0 && wall - improvedAt >= max(2.5, maxGap * 1.5 + 0.5) }
    var known: Bool { best < Double.greatestFiniteMagnitude }
}

/// Odczyt zegara meczu z klatki obrazu.
enum ClockReader {
    struct Text { let string: String; let x: Double; let y: Double }   // środek napisu, 0…1, y liczone od dołu obrazu

    private static let re = try! NSRegularExpression(pattern: #"(?<![\d:.])(\d{1,3})[:.](\d{2})(?![\d:.])"#)

    /// Zegar gry w sekundach. `expected` – dopuszczalny zakres (z godziny rozpoczęcia meczu); odrzuca np. godzinę 20:45 z planszy.
    static func parse(_ texts: [Text], expected: ClosedRange<Int>?) -> Int? {
        var best: (score: Double, secs: Int)?
        for t in texts {
            let s = t.string as NSString
            for m in re.matches(in: t.string, range: NSRange(location: 0, length: s.length)) {
                guard let mm = Int(s.substring(with: m.range(at: 1))), let ss = Int(s.substring(with: m.range(at: 2))), mm <= 130, ss < 60 else { continue }
                // zapis z kropką bywa wynikiem lub datą – przyjmujemy go tylko, gdy napis nie zawiera nic poza zegarem
                if s.substring(with: NSRange(location: m.range(at: 1).upperBound, length: 1)) == ".", s.length > m.range.length + 1 { continue }
                let secs = mm * 60 + ss
                if let e = expected, !e.contains(secs) { continue }
                // zegar meczu jest zwykle w górnym rogu ekranu
                var score = 0.0
                if t.y > 0.62 { score += 2 }
                score += abs(t.x - 0.5)
                if s.length <= 6 { score += 0.5 }
                if best == nil || score > best!.score { best = (score, secs) }
            }
        }
        return best?.secs
    }

    /// Rozpoznanie napisów (Vision) i wybór zegara. Zwraca też rozpoznane napisy – do dziennika, gdy zegara nie znaleziono.
    static func read(_ img: CGImage, expected: ClosedRange<Int>?) -> (secs: Int?, seen: [String]) {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.012
        let h = VNImageRequestHandler(cgImage: img, options: [:])
        guard (try? h.perform([req])) != nil, let obs = req.results else { return (nil, []) }
        var texts: [Text] = []
        for o in obs {
            guard let c = o.topCandidates(1).first else { continue }
            texts.append(Text(string: c.string, x: Double(o.boundingBox.midX), y: Double(o.boundingBox.midY)))
        }
        return (parse(texts, expected: expected), texts.map { $0.string })
    }

    /// Dopuszczalny zegar meczu piłkarskiego dla podanej liczby sekund od rozpoczęcia:
    /// pierwsza połowa – zegar ≈ czas od rozpoczęcia; druga – mniejszy o przerwę (ok. 15–22 min).
    static func expectedRange(sinceStart s: Double) -> ClosedRange<Int>? {
        guard s > -300 else { return nil }
        let e = Int(max(0, s))
        return max(0, e - 45 * 60)...(e + 180)
    }
}

/// Ocena jakości źródła w „sekundach kary”: lepsza jakość może być warta kilka sekund opóźnienia.
/// 4K i 1080p przy 50/60 klatkach – bez kary.
func qualityPenalty(height: Int, fps: Int) -> Double {
    let smooth = fps >= 48
    if height >= 2000 { return 0 }
    if height >= 1000 { return smooth ? 0 : 5 }
    if height >= 700 { return smooth ? 7 : 12 }
    return 25
}

/// Punkt odniesienia do porównania opóźnień: najwcześniejsze źródło z największej grupy pomiarów mieszczących się
/// w `window` sekund. Pomiar spoza grupy to inny mecz na tym kanale albo błędnie odczytany zegar – nie może
/// stać się „najszybszym źródłem”, od którego liczymy stratę pozostałych.
func lagReference(_ lags: [Double], window: Double = 150) -> Double? {
    let s = lags.sorted()
    var best: (n: Int, lo: Double)?
    for (i, lo) in s.enumerated() {
        var n = 0
        for v in s[i...] { if v - lo <= window { n += 1 } else { break } }
        if best == nil || n > best!.n { best = (n, lo) }
    }
    return best?.lo
}

/// Porównanie klatek dwóch źródeł. Zwraca: jaka część klatek `b` ma identyczny odpowiednik w `a` oraz – gdy to ten sam
/// strumień – o ile sekund `b` przychodzi później niż `a` (ujemne: wcześniej) i czy czasy obrazu (PTS) są takie same.
func matchFrames(_ a: [(h: UInt64, pts: Int64, at: Double)], _ b: [(h: UInt64, pts: Int64, at: Double)]) -> (share: Double, offset: Double?, samePts: Bool) {
    guard !a.isEmpty, !b.isEmpty else { return (0, nil, false) }
    var idx: [UInt64: Int] = [:]
    for (i, x) in a.enumerated() { idx[x.h] = i }
    var deltas: [Double] = [], same = 0
    for y in b {
        guard let i = idx[y.h] else { continue }
        deltas.append(y.at - a[i].at)
        if a[i].pts == y.pts { same += 1 }
    }
    let share = Double(deltas.count) / Double(b.count)
    guard deltas.count >= 20 else { return (share, nil, false) }
    deltas.sort()
    return (share, deltas[deltas.count / 2], same * 2 > deltas.count)
}

/// Podsłuch klatek głównego (grającego) źródła – tylko gdy działa rezerwa w tle.
final class FrameTap {
    static let shared = FrameTap()
    private let lock = NSLock()
    private var demux: ProbeDemux?
    func set(active: Bool) {
        lock.lock(); defer { lock.unlock() }
        if active { let d = ProbeDemux(); d.collectKeys = false; d.hashing = true; demux = d } else { demux = nil }
    }
    func feed(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        demux?.feed(d)
    }
    func snapshot() -> [(h: UInt64, pts: Int64, at: Double)] {
        lock.lock(); defer { lock.unlock() }
        return demux?.hashes ?? []
    }
}
