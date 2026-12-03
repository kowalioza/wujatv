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

/// Odczyt zegara meczu z obrazu.
///
/// Metoda (wersja 2):
///  1. Napisy czytamy nie z całej klatki, lecz z powiększonych pasów – górnego i dolnego – bo tam jest belka wyniku;
///     drobny zegar w pełnym kadrze bywał dla rozpoznawania za mały. Cała klatka zostaje jako ostatnia próba.
///  2. Z każdego napisu wyciągamy wszystkie zapisy „mm:ss” (z typowymi pomyłkami rozpoznawania: O zamiast 0, l zamiast 1,
///     inny znak rozdzielający) – to kandydaci, każdy z miejscem na ekranie.
///  3. O tym, który kandydat jest zegarem gry, decyduje ruch: w dwóch–trzech klatkach z tego samego źródła zegar musi
///     zmienić się o tyle sekund, ile upłynęło obrazu – w górę (piłka nożna, ręczna, rugby) albo w dół (koszykówka,
///     hokej NHL, futbol amerykański). Godzina, wynik czy data stoją w miejscu, więc odpadają same.
///     Nie polegamy już na godzinie rozpoczęcia z terminarza (bywała godziną początku studia, nie meczu).
///  4. Zegar, który stoi (przerwa w grze), nie daje pomiaru – trzeba powtórzyć.
enum ClockReader {
    struct Text { let string: String; let x: Double; let y: Double }   // środek napisu, 0…1, y liczone od dołu obrazu
    struct Cand { let secs: Int; let x: Double; let y: Double; let alone: Bool }
    struct Reading { let pts: Int64; let cands: [Cand] }
    enum Track { case running(secs: Int, pts: Int64, dir: Int, frames: Int), stopped, single(secs: Int, pts: Int64, top: Bool), none }

    private static let re = try! NSRegularExpression(pattern: #"(?<![\dA-Za-z:.])([\dOoIl|]{1,3}) ?([:;.]) ?([\dOoIl|]{2})(?![\d:.A-Za-z])"#)
    private static func digits(_ s: String) -> Int? {
        guard s.contains(where: { $0.isNumber }) else { return nil }   // same litery to nie liczba
        var out = ""
        for ch in s { out.append(ch == "O" || ch == "o" ? "0" : ch == "I" || ch == "l" || ch == "|" ? "1" : ch) }
        return Int(out)
    }

    /// Wszystkie zapisy czasu gry w rozpoznanych napisach.
    static func candidates(_ texts: [Text]) -> [Cand] {
        var out: [Cand] = []
        for t in texts {
            let s = t.string as NSString
            for m in re.matches(in: t.string, range: NSRange(location: 0, length: s.length)) {
                guard let mm = digits(s.substring(with: m.range(at: 1))), let ss = digits(s.substring(with: m.range(at: 3))), mm <= 130, ss < 60 else { continue }
                let alone = s.length <= m.range.length + 1
                // zapis z kropką bywa wynikiem lub datą – przyjmujemy go tylko, gdy napis nie zawiera nic poza zegarem
                if s.substring(with: m.range(at: 2)) == ".", !alone { continue }
                out.append(Cand(secs: mm * 60 + ss, x: t.x, y: t.y, alone: alone))
            }
        }
        return out
    }

    /// Wybór zegara z jednej klatki (bez potwierdzenia ruchem) – najpierw u góry ekranu, przy krawędzi, krótki napis.
    static func parse(_ texts: [Text], expected: ClosedRange<Int>?) -> Int? {
        var best: (score: Double, secs: Int)?
        for c in candidates(texts) {
            if let e = expected, !e.contains(c.secs) { continue }
            let score = (c.y > 0.62 ? 2.0 : 0) + abs(c.x - 0.5) + (c.alone ? 0.5 : 0)
            if best == nil || score > best!.score { best = (score, c.secs) }
        }
        return best?.secs
    }

    /// Zegar potwierdzony ruchem. `readings` – klatki jednego źródła (dowolna kolejność).
    /// Punktem wyjścia jest najnowsza klatka, w której w ogóle widać jakiś zapis czasu (w najnowszej klatce belka bywa
    /// zasłonięta powtórką – raport 3.15.1: zegar „39:00” był odczytany w starszej klatce, a wynik brzmiał „nie widać”).
    static func track(_ readings: [Reading]) -> Track {
        let rs = readings.sorted { ptsSeconds($0.pts, $1.pts) < 0 }
        guard let anchor = rs.last(where: { !$0.cands.isEmpty }) else { return .none }
        var best: (cand: Cand, dir: Int, frames: Int)?
        var stopped = false
        for c in anchor.cands {
            var up = 0, down = 0, still = 0
            for o in rs where o.pts != anchor.pts {
                let dp = ptsSeconds(anchor.pts, o.pts)   // dodatnie: klatka `o` jest starsza
                guard abs(dp) >= 0.9 else { continue }
                // ten sam napis: to samo miejsce na ekranie
                for oc in o.cands where abs(oc.x - c.x) < 0.06 && abs(oc.y - c.y) < 0.05 {
                    let dv = Double(c.secs - oc.secs)
                    if abs(dv - dp) <= 1.6 { up += 1 } else if abs(dv + dp) <= 1.6 { down += 1 } else if dv == 0 && abs(dp) >= 2 { still += 1 }
                }
            }
            let n = max(up, down)
            if n > 0, best == nil || n > best!.frames { best = (c, up >= down ? 1 : -1, n) }
            if still > 0 && n == 0 { stopped = true }
        }
        if let b = best { return .running(secs: b.cand.secs, pts: anchor.pts, dir: b.dir, frames: b.frames + 1) }
        if stopped { return .stopped }
        // bez potwierdzenia: najlepszy kandydat z jednej klatki (u góry ekranu, przy krawędzi, sam w napisie)
        var top: (score: Double, c: Cand)?
        for c in anchor.cands {
            let score = (c.y > 0.62 ? 2.0 : 0) + abs(c.x - 0.5) + (c.alone ? 0.5 : 0)
            if top == nil || score > top!.score { top = (score, c) }
        }
        if let t = top { return .single(secs: t.c.secs, pts: anchor.pts, top: t.c.y > 0.62) }
        return .none
    }

    private static func ocr(_ img: CGImage, minHeight: Float, fast: Bool = false) -> [Text] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = fast ? .fast : .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US"]   // bez tego cyfry bywały czytane jako litery innych alfabetów („Л:44”)
        req.minimumTextHeight = minHeight
        let h = VNImageRequestHandler(cgImage: img, options: [:])
        guard (try? h.perform([req])) != nil, let obs = req.results else { return [] }
        var texts: [Text] = []
        for o in obs {
            guard let c = o.topCandidates(1).first else { continue }
            texts.append(Text(string: c.string, x: Double(o.boundingBox.midX), y: Double(o.boundingBox.midY)))
        }
        return texts
    }

    /// Wycinek obrazu (ułamki szerokości i wysokości; wysokość liczona od dołu) powiększony `zoom` razy.
    private static func crop(_ img: CGImage, x0: Double, x1: Double, y0: Double, y1: Double, zoom: Double) -> CGImage? {
        let w = Double(img.width), h = Double(img.height)
        // CGImage.cropping liczy od góry
        let rect = CGRect(x: x0 * w, y: (1 - y1) * h, width: (x1 - x0) * w, height: (y1 - y0) * h).integral
        guard let whole = img.cropping(to: rect) else { return nil }
        let ow = Int(Double(whole.width) * zoom), oh = Int(Double(whole.height) * zoom)
        // obraz z przeplotem: z klatki kluczowej dekoduje się tylko jedno półpole, co druga linia jest pusta –
        // drobne cyfry zegara są wtedy pocięte w paski i nie do odczytania; czytamy samo dobre półpole
        let part = oneField(whole) ?? whole
        guard ow > 8, oh > 8, let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: ow, height: oh))
        return ctx.makeImage()
    }

    /// Dla obrazu z przeplotem zwraca jedno, dobre półpole (obraz o połowie wysokości); dla zwykłego – nil.
    /// Rozpoznanie: sąsiednie linie różnią się znacznie bardziej niż linie odległe o dwie.
    static func oneField(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w >= 32, h >= 16, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return nil }
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var d1 = 0, d2 = 0, n = 0
        var detail = [0, 0]   // zróżnicowanie obrazu w poziomie w liniach parzystych i nieparzystych
        var y = 0
        while y + 2 < h {
            var x = 0
            while x + 8 < w {
                let a = Int(px[(y * w + x) * 4 + 1]), b = Int(px[((y + 1) * w + x) * 4 + 1]), c = Int(px[((y + 2) * w + x) * 4 + 1])
                d1 += abs(a - b); d2 += abs(a - c); n += 1
                detail[y & 1] += abs(a - Int(px[(y * w + x + 8) * 4 + 1]))
                x += 8
            }
            y += 1
        }
        guard n > 0, d1 > d2 * 2, d1 / n >= 5 else { return nil }
        let keep = detail[0] >= detail[1] ? 0 : 1   // puste półpole jest jednolite – wybieramy to z treścią
        let fh = (h - keep + 1) / 2
        guard fh >= 8, let out = CGContext(data: nil, width: w, height: fh, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let dst = out.data else { return nil }
        for r in 0..<fh { memcpy(dst + r * w * 4, raw + (keep + r * 2) * w * 4, w * 4) }
        return out.makeImage()
    }

    /// Napisy z klatki. Belka wyniku leży w rogu albo w pasie przy krawędzi, więc czytamy mocno powiększone wycinki:
    /// oba górne rogi, środek góry i pas dolny. Dopiero gdy nigdzie nie ma zapisu czasu – całą klatkę.
    static func scan(_ img: CGImage) -> (cands: [Cand], seen: [String]) {
        var texts: [Text] = []
        let k = img.width >= 1800 ? 1.0 : img.width >= 1200 ? 1.5 : 2.2   // 1080p: rogi ×3, pas dolny ×1,5
        let regions: [(Double, Double, Double, Double, Double)] = [
            (0.0, 0.42, 0.76, 1.0, 3.0 * k), (0.58, 1.0, 0.76, 1.0, 3.0 * k), (0.30, 0.70, 0.80, 1.0, 3.0 * k), (0.0, 1.0, 0.0, 0.24, 1.5 * k),
        ]
        for (x0, x1, y0, y1, zoom) in regions {
            guard let b = crop(img, x0: x0, x1: x1, y0: y0, y1: y1, zoom: zoom) else { continue }
            for t in ocr(b, minHeight: 0.05) { texts.append(Text(string: t.string, x: x0 + t.x * (x1 - x0), y: y0 + t.y * (y1 - y0))) }
        }
        var cands = candidates(texts)
        if cands.isEmpty {
            // drugi sposób rozpoznawania (szybki, znak po znaku) – z cyframi w belkach wyniku radzi sobie czasem lepiej
            for (x0, x1, y0, y1, zoom) in regions.prefix(3) {
                guard let b = crop(img, x0: x0, x1: x1, y0: y0, y1: y1, zoom: zoom) else { continue }
                for t in ocr(b, minHeight: 0.05, fast: true) { texts.append(Text(string: t.string, x: x0 + t.x * (x1 - x0), y: y0 + t.y * (y1 - y0))) }
            }
            cands = candidates(texts)
        }
        if cands.isEmpty {
            let full = ocr(crop(img, x0: 0, x1: 1, y0: 0, y1: 1, zoom: 1) ?? img, minHeight: 0.012)
            texts.append(contentsOf: full)
            cands = candidates(full)
        }
        // ten sam zegar odczytany w dwóch nakładających się wycinkach liczy się raz
        var uniq: [Cand] = []
        for c in cands where !uniq.contains(where: { $0.secs == c.secs && abs($0.x - c.x) < 0.06 && abs($0.y - c.y) < 0.05 }) { uniq.append(c) }
        return (uniq, texts.map { $0.string })
    }

    /// Jedna klatka, bez potwierdzenia ruchem (zostawione dla testu i prostych przypadków).
    static func read(_ img: CGImage, expected: ClosedRange<Int>?) -> (secs: Int?, seen: [String]) {
        let s = scan(img)
        let texts = s.cands.map { Text(string: String(format: "%d:%02d", $0.secs / 60, $0.secs % 60), x: $0.x, y: $0.y) }
        return (parse(texts, expected: expected), s.seen)
    }

    /// Dopuszczalny zegar meczu piłkarskiego dla podanej liczby sekund od rozpoczęcia (pomocniczo, gdy jest tylko jedna klatka).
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
