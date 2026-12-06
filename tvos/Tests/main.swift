import Foundation
import Darwin
import CoreGraphics
import CoreText

// Testy silnika na żywo – kompilowane na maszynie budującej razem z HLS.swift i TSFilter.swift:
//   swiftc -O tvos/Sources/HLS.swift tvos/Sources/TSFilter.swift tvos/Sources/Hub.swift tvos/Sources/Names.swift tvos/Sources/EpgFiles.swift tvos/Sources/ProbeCore.swift tvos/Tests/main.swift -o hlsfuzz && ./hlsfuzz
// Najpierw poprawny strumień (H.264 + AAC), potem tysiące uszkodzonych wariantów. Każdy błąd zakresu / pustej wartości
// kończy program błędem – CI wtedy przerywa budowanie, zanim wersja trafi na Apple TV.

var logLines: [String] = []
func dlog(_ tag: String, _ text: String) { logLines.append("[\(tag)] \(text)") }
extension Double { var s1: String { String(format: "%.1f", self) } }

struct RNG { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) } }

func crc32mpeg(_ d: [UInt8]) -> UInt32 {
    var c: UInt32 = 0xFFFFFFFF
    for b in d { c ^= UInt32(b) << 24; for _ in 0..<8 { c = c & 0x80000000 != 0 ? (c << 1) ^ 0x04C11DB7 : c << 1 } }
    return c
}
func psi(pid: Int, _ section: [UInt8]) -> [UInt8] {
    var sec = section; let c = crc32mpeg(sec); sec += [UInt8(c >> 24), UInt8(c >> 16 & 255), UInt8(c >> 8 & 255), UInt8(c & 255)]
    var p: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 255), 0x10, 0x00] + sec
    while p.count < 188 { p.append(0xFF) }
    return p
}
func pat() -> [UInt8] { psi(pid: 0, [0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xE1, 0x00]) }
func pmt() -> [UInt8] {
    psi(pid: 0x100, [0x02, 0xB0, 0x17, 0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x01, 0xF0, 0x00,
                     0x1B, 0xE1, 0x01, 0xF0, 0x00,   // H.264, pid 0x101
                     0x0F, 0xE1, 0x02, 0xF0, 0x00])  // AAC, pid 0x102
}
func pts(_ v: Int64) -> [UInt8] {
    [UInt8(0x21 | ((v >> 29) & 0x0E)), UInt8((v >> 22) & 0xFF), UInt8(0x01 | ((v >> 14) & 0xFE)), UInt8((v >> 7) & 0xFF), UInt8(0x01 | ((v << 1) & 0xFE))]
}
var cc: [Int: UInt8] = [:]
func pes(pid: Int, stream: UInt8, ts: Int64, payload: [UInt8], key: Bool) -> [UInt8] {
    var data: [UInt8] = [0, 0, 1, stream, 0, 0, 0x80, 0x80, 5] + pts(ts) + payload
    var out: [UInt8] = []
    var first = true
    while !data.isEmpty {
        let c = cc[pid, default: 0]; cc[pid] = (c + 1) & 15
        var hdr: [UInt8] = [0x47, UInt8(pid >> 8) | (first ? 0x40 : 0), UInt8(pid & 255)]
        let room = 184
        if first && key {
            hdr += [0x30 | c, 7, 0x50, 0, 0, 0, 0, 0, 0]   // adaptation: random access + PCR
            let take = min(data.count, room - 8)
            var pkt = hdr + data.prefix(take); data.removeFirst(take)
            while pkt.count < 188 { pkt.insert(0xFF, at: 12) ; pkt[4] += 1 }
            out += pkt
        } else if data.count < room {
            let stuff = room - data.count - 1
            hdr += [0x30 | c, UInt8(stuff)] + (stuff > 0 ? [0x00] + [UInt8](repeating: 0xFF, count: stuff - 1) : [])
            out += hdr + data; data = []
        } else {
            hdr += [0x10 | c]
            out += hdr + data.prefix(room); data.removeFirst(room)
        }
        first = false
    }
    return out
}
func validStream(seconds: Int) -> [UInt8] {
    var s: [UInt8] = []
    for f in 0..<(seconds * 25) {
        let ts = Int64(90_000 + f * 3600)
        if f % 25 == 0 { s += pat(); s += pmt() }
        let key = f % 25 == 0
        let nal: [UInt8] = key ? [0, 0, 0, 1, 0x67, 0x64, 0, 0x28, 0, 0, 0, 1, 0x68, 0xEE, 0x3C, 0x80, 0, 0, 0, 1, 0x65] : [0, 0, 0, 1, 0x41]
        s += pes(pid: 0x101, stream: 0xE0, ts: ts, payload: nal + [UInt8](repeating: 0x5A, count: key ? 3000 : 600), key: key)
        if f % 2 == 0 { s += pes(pid: 0x102, stream: 0xC0, ts: ts, payload: [0xFF, 0xF1, 0x50, 0x80] + [UInt8](repeating: 1, count: 300), key: false) }
    }
    return s
}

let h = HLS.shared
var rng = RNG(s: 0x9E3779B97F4A7C15)
var gen = 1
func feedAll(_ s: [UInt8], chunks: Bool) {
    var i = 0
    while i < s.count {
        // jak w aplikacji: LiveSource podaje zawsze pełne pakiety po 188 bajtów
        let n = chunks ? 188 * (1 + rng.int(100)) : s.count
        let e = min(s.count, i + n)
        h.feed(Data(s[i..<e]), gen: gen)
        i = e
        if rng.int(8) == 0 { _ = h.playlist(gen: gen); _ = h.segment(gen: gen, seq: rng.int(80)) }
    }
    _ = h.playlist(gen: gen); _ = h.totalDuration; _ = h.noIDR; _ = h.isInterlaced; _ = h.audioBroken; _ = h.codecName
}

// 1. poprawny strumień
h.reset(gen: gen)
let good = validStream(seconds: 20)
feedAll(good, chunks: true)
print("poprawny strumień: odcinków \(h.count), czas \(String(format: "%.1f", h.totalDuration)) s, \(h.codecName), noIDR=\(String(describing: h.noIDR))")
guard h.count >= 3, h.playlist(gen: gen)?.contains("#EXTINF") == true else { print("BŁĄD: z poprawnego strumienia nie powstała lista"); exit(1) }

// 2. uszkodzone warianty
let rounds = 3000
for r in 0..<rounds {
    gen += 1
    h.reset(gen: gen)
    var s = Array(good.prefix(188 * (200 + rng.int(3000))))
    switch r % 6 {
    case 0: for _ in 0..<(1 + rng.int(400)) { s[rng.int(s.count)] = UInt8(rng.int(256)) }                  // losowe bajty
    case 1: for _ in 0..<(1 + rng.int(60)) { let p = rng.int(s.count / 188) * 188; if p + 5 < s.count { s[p + 3] |= 0x20; s[p + 4] = 0xFF } } // długość adaptacji 255
    case 2: for _ in 0..<(1 + rng.int(60)) { let p = rng.int(s.count / 188) * 188; if p + 188 <= s.count { for k in 4..<188 { s[p + k] = UInt8(rng.int(256)) } } } // całe pakiety śmieci
    case 3: s = (0..<(188 * 500)).map { _ in UInt8(rng.int(256)) }; for k in stride(from: 0, to: s.count, by: 188) { s[k] = 0x47 } // same nagłówki 0x47
    case 4: let cut = rng.int(s.count / 188) * 188; s.removeSubrange(cut..<min(s.count, cut + 188 * rng.int(30)))  // wycięte pakiety
    default: for _ in 0..<(1 + rng.int(80)) { let p = rng.int(s.count / 188) * 188; if p + 20 < s.count { s[p + 1] |= 0x40; s[p + 12] = 0xFF; s[p + 13] = 0xFF } } // nagłówki PES z dużymi długościami
    }
    feedAll(s, chunks: true)
}
print("uszkodzone strumienie: \(rounds) wariantów – bez awarii")

// 3. Bufor wejściowy strumienia (LiveSource.carry): pamięć nie może rosnąć razem z odebraną transmisją.
// Porównanie starej metody (removeFirst na Data) z nową (zwarta kopia reszty) – 300 MB „transmisji” w porcjach po ~100 KB.
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}
let chunk = Data(repeating: 0x47, count: 100_003)
func soak(_ old: Bool) -> Double {
    var carry = Data()
    let m0 = footprintMB()
    var peak = m0
    for i in 0..<3000 {
        carry.append(chunk)
        let n = carry.count / 188 * 188
        if old { carry.removeFirst(n) } else { carry = n < carry.count ? Data(carry.dropFirst(n)) : Data() }
        if i % 100 == 0 { peak = max(peak, footprintMB()) }
    }
    peak = max(peak, footprintMB())
    precondition(carry.count < 188)
    return peak - m0
}
let grewNew = soak(false)
let grewOld = soak(true)
print(String(format: "bufor wejściowy, 300 MB transmisji: nowa metoda +%.0f MB, stara metoda (removeFirst) +%.0f MB", grewNew, grewOld))
guard grewNew < 30 else { print("BŁĄD: bufor wejściowy rośnie razem z transmisją"); exit(1) }


// 4. Symulacja dostawcy: zerwanie połączenia i różne zachowania serwera po ponownym połączeniu (TSFilter).
// Sprawdzamy to, co widz zobaczyłby na ekranie: obraz bez powtórek (czas obrazu tylko rośnie) i bez dziur.
func fail(_ m: String) -> Never { print("BŁĄD: " + m); print(logLines.suffix(12).joined(separator: "\n")); exit(1) }
/// strumień o losowej treści (jak prawdziwy obraz), klatka kluczowa co 1 s; `from` – numer pierwszej klatki, `tsBase` – przesunięcie czasu
func randStream(frames: Range<Int>, seed: UInt64, tsBase: Int64 = 90_000) -> [UInt8] {
    var r = RNG(s: seed)
    var s: [UInt8] = []
    for f in frames {
        let ts = tsBase + Int64(f) * 3600
        if f % 25 == 0 { s += pat(); s += pmt() }
        let key = f % 25 == 0
        let nal: [UInt8] = key ? [0, 0, 0, 1, 0x67, 0x64, 0, 0x28, 0, 0, 0, 1, 0x68, 0xEE, 0x3C, 0x80, 0, 0, 0, 1, 0x65] : [0, 0, 0, 1, 0x41]
        let body = (0..<(key ? 3000 : 400 + r.int(800))).map { _ in UInt8(truncatingIfNeeded: r.next()) }
        s += pes(pid: 0x101, stream: 0xE0, ts: ts, payload: nal + body, key: key)
        if f % 2 == 0 { s += pes(pid: 0x102, stream: 0xC0, ts: ts, payload: [0xFF, 0xF1, 0x50, 0x80] + (0..<300).map { _ in UInt8(truncatingIfNeeded: r.next()) }, key: false) }
    }
    return s
}
/// numer bajtu, od którego zaczyna się klatka `f` (pierwszy pakiet PES obrazu o tym czasie)
func offsetOfFrame(_ s: [UInt8], _ f: Int, tsBase: Int64 = 90_000) -> Int {
    var i = 0
    while i + 188 <= s.count {
        let ok: Bool = s.withUnsafeBytes { b in TSFilter.videoPTS(UnsafeRawBufferPointer(rebasing: b[i..<(i + 188)])) == tsBase + Int64(f) * 3600 }
        if ok { return i }
        i += 188
    }
    return s.count
}
/// podaje dane filtrowi w porcjach o losowej długości (jak z sieci – nie po pełnych pakietach)
func pump(_ f: TSFilter, _ s: ArraySlice<UInt8>, into out: inout [UInt8]) {
    var i = s.startIndex
    while i < s.endIndex {
        let e = min(s.endIndex, i + 1 + rng.int(40_000))
        out += f.process(Data(s[i..<e]), rate: 30_000)
        i = e
    }
}
/// czasy obrazu (s) kolejnych klatek w danych wyjściowych
func videoTimes(_ s: [UInt8]) -> [Double] {
    var t: [Double] = []
    var i = 0
    s.withUnsafeBytes { b in
        while i + 188 <= b.count { if let p = TSFilter.videoPTS(UnsafeRawBufferPointer(rebasing: b[i..<(i + 188)])) { t.append(Double(p) / 90000) }; i += 188 }
    }
    return t
}
func mediaPackets(_ s: [UInt8]) -> [[UInt8]] {
    stride(from: 0, to: s.count / 188 * 188, by: 188).compactMap { i in
        let pid = (Int(s[i + 1] & 0x1F) << 8) | Int(s[i + 2])
        return pid == 0x101 || pid == 0x102 ? Array(s[i..<(i + 188)]) : nil
    }
}
func checkTimeline(_ name: String, _ out: [UInt8], maxGap: Double, last: Double) {
    let t = videoTimes(out)
    guard t.count > 10 else { fail("\(name): prawie brak obrazu na wyjściu (\(t.count) klatek)") }
    for k in 1..<t.count where t[k] <= t[k - 1] { fail("\(name): powtórzony obraz – czas \(t[k]) s po \(t[k - 1]) s") }
    let gaps = zip(t.dropFirst(), t).map { $0 - $1 }
    if let g = gaps.max(), g > maxGap { fail("\(name): dziura w obrazie \(String(format: "%.2f", g)) s (dozwolone \(maxGap) s)") }
    if abs((t.last ?? 0) - last) > 0.05 { fail("\(name): obraz kończy się na \(t.last ?? 0) s, oczekiwano \(last) s") }
    print("  \(name): klatek \(t.count), największa przerwa \(String(format: "%.2f", gaps.max() ?? 0)) s – OK")
}
print("symulacja dostawcy:")
let total = 60 * 25, cutF = 30 * 25
let base1 = randStream(frames: 0..<total, seed: 11)
let lastT = (90_000 + Double(total - 1) * 3600) / 90000
for round in 0..<20 {
    // A. serwer po ponownym połączeniu wysyła jeszcze raz ostatnie ~10–25 s bajt w bajt (najczęstszy przypadek w raportach)
    do {
        let f = TSFilter(); var out: [UInt8] = []
        let cut = offsetOfFrame(base1, cutF) + 188 * rng.int(400) + rng.int(188)   // zerwanie w środku pakietu
        pump(f, base1[0..<cut], into: &out)
        f.reconnected()
        let back = offsetOfFrame(base1, cutF - (250 + rng.int(375)))
        pump(f, base1[back...], into: &out)
        if mediaPackets(out) != mediaPackets(base1) { fail("A: obraz po ponownym połączeniu różni się od nadanego (powtórka albo dziura)") }
        if round == 0 { checkTimeline("A powtórka bajt w bajt", out, maxGap: 0.05, last: lastT) }
    }
    // B. serwer powtarza starszy obraz w innym „opakowaniu” (te same czasy, inne bajty)
    do {
        let f = TSFilter(); var out: [UInt8] = []
        let cut = offsetOfFrame(base1, cutF + rng.int(20))
        pump(f, base1[0..<cut], into: &out)
        f.reconnected()
        let back = cutF - (100 + rng.int(500))
        let other = randStream(frames: back..<total, seed: 99 + UInt64(round))
        pump(f, other[...], into: &out)
        if round == 0 { checkTimeline("B powtórka w innym opakowaniu", out, maxGap: 1.05, last: lastT) }
        else { let t = videoTimes(out); for k in 1..<t.count where t[k] <= t[k - 1] { fail("B: powtórzony obraz") } }
    }
    // C. serwer po przerwie nadaje od razu nowy obraz (bez powtórki) – nic z nowego obrazu nie może przepaść
    do {
        let f = TSFilter(); var out: [UInt8] = []
        let cut = offsetOfFrame(base1, cutF)
        pump(f, base1[0..<cut], into: &out)
        f.reconnected()
        let gapF = 25 + rng.int(100)
        let fresh = randStream(frames: (cutF + gapF)..<total, seed: 500 + UInt64(round))
        pump(f, fresh[...], into: &out)
        let t = videoTimes(out)
        let firstNew = (90_000 + Double(cutF + gapF) * 3600) / 90000
        guard let k = t.firstIndex(where: { $0 >= firstNew - 0.001 }), t[k] - firstNew < 0.05 else { fail("C: nowy obraz po ponownym połączeniu przepadł (pierwsza klatka po przerwie: \(t.first { $0 >= firstNew } ?? -1) s, oczekiwano \(firstNew) s)") }
        if round == 0 { checkTimeline("C nowy obraz od razu", out, maxGap: Double(gapF) / 25 + 0.06, last: lastT) }
    }
}
// D. serwer uruchomił koder od nowa – czas obrazu skacze o godzinę: obraz płynie dalej, odcinek dostaje znacznik nieciągłości
do {
    let f = TSFilter(); var out: [UInt8] = []; var discs = 0
    f.onDiscontinuity = { discs += 1 }
    pump(f, base1[0..<offsetOfFrame(base1, cutF)], into: &out)
    f.reconnected()
    let jumped = randStream(frames: 0..<500, seed: 777, tsBase: 90_000 + 3600 * 90_000)
    pump(f, jumped[...], into: &out)
    let t = videoTimes(out)
    guard discs == 1, (t.last ?? 0) > 3600 else { fail("D: skok czasu obrazu – nieciągłości \(discs), ostatni czas \(t.last ?? 0) s") }
    print("  D skok czasu obrazu: nieciągłość zgłoszona, obraz płynie dalej – OK")
}
// E. długa transmisja przez prawdziwy filtr – pamięć filtra nie może rosnąć razem z danymi
do {
    let f = TSFilter()
    let blob = randStream(frames: 0..<(25 * 120), seed: 4242)
    let m0 = footprintMB(); var peak = m0
    for k in 0..<40 {
        var i = 0
        while i < blob.count { let e = min(blob.count, i + 65_536 + 7); _ = f.process(Data(blob[i..<e]), rate: 30_000); i = e }
        if k == 20 { f.reconnected() }
        peak = max(peak, footprintMB())
    }
    let mb = Double(blob.count * 40) / 1_048_576
    print(String(format: "  E filtr, %.0f MB transmisji: pamięć +%.0f MB", mb, peak - m0))
    guard peak - m0 < 60 else { fail("filtr strumienia zajmuje coraz więcej pamięci") }
}

// 5. Znaczniki dat w liście HLS (pomiar prawdziwego zapasu odtwarzacza Apple)
do {
    gen += 1
    h.reset(gen: gen)
    h.startMode = .full
    let s = randStream(frames: 0..<(25 * 20), seed: 31337)
    var i = 0
    while i < s.count { let e = min(s.count, i + 188 * 50); h.feed(Data(s[i..<e]), gen: gen); i = e }
    guard let pl = h.playlist(gen: gen) else { fail("lista HLS nie powstała") }
    let lines = pl.split(separator: "\n")
    let pdt = lines.filter { $0.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") }
    let inf = lines.filter { $0.hasPrefix("#EXTINF:") }
    guard pdt.count == inf.count, pdt.count >= 3 else { fail("znaczniki dat: \(pdt.count), odcinków: \(inf.count)") }
    let fmt = ISO8601DateFormatter(); fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let d0 = fmt.date(from: String(pdt[0].dropFirst("#EXT-X-PROGRAM-DATE-TIME:".count))),
          let d1 = fmt.date(from: String(pdt[1].dropFirst("#EXT-X-PROGRAM-DATE-TIME:".count))) else { fail("nieczytelna data w liście") }
    let dur0 = Double(inf[0].dropFirst(8).dropLast()) ?? -1
    guard abs(d1.timeIntervalSince(d0) - dur0) < 0.01 else { fail("daty odcinków nie zgadzają się z ich długością") }
    let listed = inf.compactMap { Double($0.dropFirst(8).dropLast()) }.reduce(0, +)
    guard let rc = h.realCushion(playDate: d0, gen: gen), rc >= listed - 0.01, rc <= listed + 1.1 else { fail("zapas rzeczywisty \(String(describing: h.realCushion(playDate: d0, gen: gen))) przy liście \(listed) s") }
    print(String(format: "znaczniki dat w liście: %d odcinków, zapas od początku listy %.1f s (lista %.1f s) – OK", inf.count, rc, listed))
    let fr = h.frameRate
    guard fr > 24.5 && fr < 25.5 else { fail("liczba klatek z czasów obrazu: \(fr) (oczekiwano 25)") }
    print(String(format: "liczba klatek z czasów obrazu: %.2f/s – OK", fr))
}
// 5b. Klatki kluczowe rozpoznawalne dopiero w drugim pakiecie (długi nagłówek SEI, bez flagi „punkt wejścia”):
// odcinki i tak mają być cięte co klatkę kluczową (tu co 1 s), a nie co 10 s
do {
    gen += 1
    h.reset(gen: gen)
    var s: [UInt8] = []
    for f in 0..<(25 * 20) {
        let ts = Int64(90_000 + f * 3600)
        if f % 25 == 0 { s += pat(); s += pmt() }
        let key = f % 25 == 0
        let nal: [UInt8] = key ? [0, 0, 0, 1, 0x06] + [UInt8](repeating: 0x5A, count: 300) + [0, 0, 0, 1, 0x67, 0x64, 0, 0x28, 0, 0, 0, 1, 0x65] : [0, 0, 0, 1, 0x41]
        s += pes(pid: 0x101, stream: 0xE0, ts: ts, payload: nal + [UInt8](repeating: 0x5A, count: key ? 3000 : 600), key: false)
        if f % 2 == 0 { s += pes(pid: 0x102, stream: 0xC0, ts: ts, payload: [0xFF, 0xF1, 0x50, 0x80] + [UInt8](repeating: 1, count: 300), key: false) }
    }
    var i = 0
    while i < s.count { let e = min(s.count, i + 188 * (1 + rng.int(60))); h.feed(Data(s[i..<e]), gen: gen); i = e }
    guard h.count >= 15, h.targetDuration <= 2 else { fail("klatki kluczowe w drugim pakiecie: odcinków \(h.count), najdłuższy \(h.targetDuration) s (oczekiwano ok. 19 po 1 s)") }
    print("klatki kluczowe rozpoznane w dalszym pakiecie: odcinków \(h.count), najdłuższy \(h.targetDuration) s – OK")
}

// 6. Bufor kanału (Hub, z którego czyta VLC): zawartość zawsze zgodna z nadanymi bajtami, także po obcięciu do 48 MB
do {
    func byte(_ k: Int64) -> UInt8 { UInt8(truncatingIfNeeded: (k &* 2654435761) >> 13) }
    let hub = Hub.shared
    let g = hub.reset()
    var sent: Int64 = 0
    var checks = 0
    while sent < 130 << 20 {
        let n = 1 + rng.int(200_000)
        let s0 = sent
        let d = Data((0..<n).map { byte(s0 + Int64($0)) })
        hub.append(d, gen: g); sent += Int64(n)
        guard hub.end == sent, hub.end - hub.start <= (48 << 20) + 200_000 else { fail("Hub: zakres \(hub.start)–\(hub.end), wysłano \(sent)") }
        if rng.int(3) == 0 {
            let from = hub.start + Int64(rng.int(Int(hub.end - hub.start)))
            let (r, next, gone) = hub.read(from: from, max: 1 + rng.int(300_000), gen: g)
            guard !gone, let r = r, next == from + Int64(r.count) else { fail("Hub: odczyt od \(from) nieudany") }
            var ok = true
            r.withUnsafeBytes { b in for i in stride(from: 0, to: b.count, by: 97) where b[i] != byte(from + Int64(i)) { ok = false; break } }
            guard ok else { fail("Hub: odczytane bajty różnią się od nadanych (od \(from))") }
            checks += 1
        }
    }
    let t = hub.tail(5 << 20)
    var ok = t.count == 5 << 20
    t.withUnsafeBytes { b in for i in stride(from: 0, to: b.count, by: 101) where b[i] != byte(sent - Int64(b.count) + Int64(i)) { ok = false; break } }
    guard ok else { fail("Hub: końcówka bufora niezgodna") }
    let (r0, _, _) = hub.read(from: 0, max: 1000, gen: g)   // sprzed początku bufora – czyta od najstarszego trzymanego bajtu
    guard let r0 = r0, r0.first == byte(hub.start) else { fail("Hub: odczyt sprzed początku bufora") }
    print(String(format: "bufor kanału: %.0f MB przesłane, trzyma %.0f MB, %d sprawdzonych odczytów – OK", Double(sent) / 1_048_576, hub.heldMB, checks))
}
// 7. Nazwy kanałów: ten sam kanał zapisany różnie na różnych kontach musi dać ten sam klucz
do {
    func eq(_ a: String, _ b: String) { if a != b { fail("nazwy: „\(a)” ≠ „\(b)”") } }
    eq(altKey("[PL] Canal+ Sport FHD"), "canal+ sport")
    eq(altKey("PL: CANAL+ SPORT ᴿᴬᵂ"), "canal+ sport")
    eq(altKey("PL | Canal+ Sport FHD VIP"), "canal+ sport")
    eq(altKey("|PL| Canal+ Sport (H265)"), "canal+ sport")
    eq(altKey("PL ★ TVN 24 HD"), "tvn 24")
    eq(altKey("Sky.Sports.Football.HD.uk"), "sky sports football uk")
    eq(looseKey(altKey("PL: TVP 1 HD")), looseKey(altKey("TVP1")))
    eq(looseKey(altKey("Discovery Channel")), looseKey(altKey("PL | Discovery HD")))
    eq(epgCountry(name: "UK: Sky Sports F1", epgId: nil) ?? "-", "uk")
    eq(epgCountry(name: "[PL] Polsat", epgId: nil) ?? "-", "pl")
    eq(epgCountry(name: "ESPN", epgId: "ESPN.us") ?? "-", "us")
    eq(epgCountry(name: "USA | ESPN", epgId: "") ?? "-", "us")
    eq(epgCountry(name: "Polsat", epgId: nil) ?? "-", "-")
    print("nazwy kanałów i kraje – OK")
}

// 8. Program TV z pliku .xml.gz: rozpakowanie (porównanie bajt w bajt z oryginałem) i dopasowanie kanałów
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("epgtest-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date(timeIntervalSince1970: 1_796_232_600)   // 2026-12-02 17:30 UTC
    var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<tv>\n"
    xml += "<channel id=\"TVP1.pl\"><display-name>TVP 1 HD</display-name></channel>\n"
    xml += "<channel id=\"Sky.Sports.Football.HD.uk\"><display-name>Sky.Sports.Football.HD.uk</display-name></channel>\n"
    xml += "<channel id=\"NBA-ClevelandCavaliers.us\"><display-name>NBA-ClevelandCavaliers.us</display-name></channel>\n"
    xml += "<channel id=\"Wypelniacz.pl\"><display-name>Wypełniacz</display-name></channel>\n"
    xml += "<programme start=\"20261202180000 +0100\" stop=\"20261202190000 +0100\" channel=\"TVP1.pl\"><title lang=\"pl\">Teleexpress &amp; pogoda</title></programme>\n"
    xml += "<programme start=\"20261202190000 +0100\" stop=\"20261202193000 +0100\" channel=\"TVP1.pl\"><title>Wiadomości</title></programme>\n"
    xml += "<programme start=\"20251202000000 +0000\" stop=\"20251202030000 +0000\" channel=\"TVP1.pl\"><title>Sprzed roku</title></programme>\n"
    xml += "<programme start=\"20261202170000 +0000\" stop=\"20261202190000 +0000\" channel=\"Sky.Sports.Football.HD.uk\"><title>Live: Chelsea v Palace</title></programme>\n"
    xml += "<programme start=\"20261203000000 +0000\" stop=\"20261203030000 +0000\" channel=\"NBA-ClevelandCavaliers.us\"><title>Cavaliers vs Pacers</title></programme>\n"
    // dużo słabo ściśliwych danych: plik .gz większy niż jedna porcja odczytu (64 KB), plik wynikowy – kilka MB
    var r = RNG(s: 2026)
    for i in 0..<40_000 {
        let t = (0..<24).map { _ in String(UnicodeScalar(UInt8(97 + r.int(26)))) }.joined()
        xml += "<programme start=\"20270101000000 +0000\" stop=\"20270101010000 +0000\" channel=\"Wypelniacz.pl\"><title>\(t) \(i)</title></programme>\n"
    }
    xml += "</tv>\n"
    let plain = dir.appendingPathComponent("guide.xml"), gz = dir.appendingPathComponent("guide.xml.gz"), back = dir.appendingPathComponent("back.xml")
    let original = Data(xml.utf8)
    try? original.write(to: plain)
    let pr = Process()
    pr.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    pr.arguments = ["-k", plain.path]
    do { try pr.run() } catch { fail("nie udało się uruchomić gzip: \(error)") }
    pr.waitUntilExit()
    guard pr.terminationStatus == 0, let gzSize = (try? FileManager.default.attributesOfItem(atPath: gz.path))?[.size] as? Int, gzSize > 100_000 else { fail("gzip nie przygotował pliku testowego") }
    guard Gunzip.isGzip(gz), !Gunzip.isGzip(plain) else { fail("rozpoznanie pliku .gz") }
    guard Gunzip.file(gz, to: back), let got = try? Data(contentsOf: back), got == original else { fail("rozpakowany plik różni się od oryginału") }
    // plik urwany w połowie i plik, który nie jest gzipem – mają dać „false”, nie błąd programu
    let cut = dir.appendingPathComponent("cut.gz")
    try? (try? Data(contentsOf: gz))?.prefix(gzSize / 2).write(to: cut)
    guard !Gunzip.file(cut, to: dir.appendingPathComponent("cut.xml")), !Gunzip.file(plain, to: dir.appendingPathComponent("no.xml")) else { fail("uszkodzony plik .gz uznany za poprawny") }
    let g = XmltvParser.parse(file: back, hours: 30, now: now)
    func title(_ name: String, _ id: String?) -> String { g.find(name: name, epgId: id)?.first?.title ?? "-" }
    func eq(_ a: String, _ b: String) { if a != b { fail("program TV: „\(a)” zamiast „\(b)”") } }
    eq(title("PL: TVP 1 FHD", nil), "Teleexpress & pogoda")          // po nazwie
    eq(title("PL | TVP1 HD", nil), "Teleexpress & pogoda")           // nazwa bez odstępu
    eq(title("coś innego", "tvp1.PL"), "Teleexpress & pogoda")       // po identyfikatorze od dostawcy
    eq(title("UK: SKY SPORTS FOOTBALL ᴴᴰ", nil), "Live: Chelsea v Palace")
    eq(title("NBA: CLEVELAND CAVALIERS ᴴᴰ", nil), "Cavaliers vs Pacers")
    eq(title("PL: Kanał, którego nie ma", nil), "-")
    guard g.find(name: "TVP 1", epgId: nil)?.count == 2 else { fail("program TV: audycja sprzed roku nie została odfiltrowana") }
    guard g.find(name: "Wypełniacz", epgId: nil) == nil else { fail("program TV: audycje spoza okna 30 h nie zostały odfiltrowane") }
    print(String(format: "program TV z .xml.gz: %.1f MB po rozpakowaniu (%.0f KB .gz), dopasowanie po nazwie, nazwie luźnej i identyfikatorze – OK", Double(original.count) / 1_048_576, Double(gzSize) / 1024))
}
// 9. Porównanie źródeł: rozbiór strumienia, „świeżość” źródła, odczyt zegara meczu
do {
    // a) klatki kluczowe i czasy obrazu
    let d = ProbeDemux()
    let st = randStream(frames: 0..<(25 * 12), seed: 77)
    var i = 0
    while i < st.count { let e = min(st.count, i + 1 + rng.int(30_000)); d.feed(Data(st[i..<e])); i = e }
    // ostatnia klatka kluczowa (11. sekunda) zamyka się dopiero z początkiem następnej klatki – jest w strumieniu, więc ją mamy
    guard d.keys.count == 6, d.frames == 300, let last = d.keys.last, abs(ptsSeconds(last.pts, d.firstPts) - 11.0) < 0.01,
          abs(ptsSeconds(d.lastPts, d.firstPts) - 299.0 / 25) < 0.01 else {
        fail("porównanie źródeł: klatek kluczowych \(d.keys.count), klatek \(d.frames), ostatnia kluczowa \(d.keys.last.map { ptsSeconds($0.pts, d.firstPts) } ?? -1) s")
    }
    guard last.nals.contains(where: { $0.first == 0x67 }), last.nals.contains(where: { $0.first == 0x65 }) else { fail("porównanie źródeł: klatka kluczowa bez SPS/IDR") }
    // b) świeżość: serwer wysyła na start 20 s starego obrazu jedną porcją, potem nadaje na bieżąco porcjami co 2 s z opóźnieniem 7 s
    var est = EdgeEstimator()
    let t0 = 1_800_000_000.0
    func p90(_ sec: Double) -> Int64 { Int64(sec * 90000) }
    // obraz o czasie P powstał o godzinie t0 + P; źródło oddaje go najwcześniej 7 s później
    est.add(wall: t0 + 107, pts: p90(80)); est.add(wall: t0 + 107.2, pts: p90(100))
    var w = t0 + 107.2
    var settledAt = -1.0
    while w < t0 + 125 {
        w += 0.1
        let newest = floor((w - t0 - 7) / 2) * 2     // porcje co 2 s
        est.add(wall: w, pts: p90(max(100, newest)))
        if settledAt < 0, est.settled(at: w) { settledAt = w - (t0 + 107) }
    }
    guard abs(est.best - (t0 + 7)) < 0.15, settledAt > 2.9, settledAt < 6.5 else { fail("porównanie źródeł: świeżość \(est.best - t0) s (oczekiwano 7), ustalona po \(settledAt) s") }
    // c) zegar meczu z rozpoznanych napisów
    typealias T = ClockReader.Text
    func eq(_ a: Int?, _ b: Int?, _ what: String) { if a != b { fail("zegar meczu (\(what)): \(String(describing: a)) zamiast \(String(describing: b))") } }
    let second = ClockReader.expectedRange(sinceStart: Double(84 * 60))      // 84 min od rozpoczęcia = ok. 67. minuta gry
    eq(ClockReader.parse([T(string: "BAR 1 - 0 ATM 67:12", x: 0.2, y: 0.92), T(string: "20:45", x: 0.5, y: 0.1)], expected: second), 67 * 60 + 12, "pasek wyniku")
    eq(ClockReader.parse([T(string: "67:12", x: 0.12, y: 0.93), T(string: "70:00", x: 0.5, y: 0.2)], expected: second), 67 * 60 + 12, "zegar u góry przed napisem na dole")
    eq(ClockReader.parse([T(string: "20:45", x: 0.5, y: 0.9)], expected: second), nil, "godzina zamiast zegara")
    eq(ClockReader.parse([T(string: "Wynik 2.1 po 02.12.2026", x: 0.5, y: 0.9)], expected: nil), nil, "data")
    eq(ClockReader.parse([T(string: "12:34:56", x: 0.5, y: 0.9)], expected: nil), nil, "godzina z sekundami")
    eq(ClockReader.parse([T(string: "5:07", x: 0.1, y: 0.9)], expected: ClockReader.expectedRange(sinceStart: 320)), 307, "początek meczu")
    // c1) zegar potwierdzony ruchem: w górę, w dół, stojący; pomyłki rozpoznawania (O zamiast 0, l zamiast 1)
    do {
        typealias C = ClockReader.Cand
        typealias R = ClockReader.Reading
        func c(_ m: Int, _ s: Int, _ x: Double, _ y: Double) -> C { C(secs: m * 60 + s, x: x, y: y, alone: true) }
        let p0: Int64 = 900_000, p4 = p0 + 4 * 90000, p2 = p0 + 2 * 90000
        if case .running(let secs, let pts, let dir, let n) = ClockReader.track([R(pts: p0, cands: [c(67, 12, 0.2, 0.9), c(20, 45, 0.5, 0.1)]), R(pts: p4, cands: [c(67, 16, 0.2, 0.9), c(20, 45, 0.5, 0.1)]), R(pts: p2, cands: [c(67, 14, 0.2, 0.9)])]) {
            guard secs == 67 * 60 + 16, pts == p4, dir == 1, n == 3 else { fail("zegar w górę: \(secs) \(dir) \(n)") }
        } else { fail("zegar w górę: nie rozpoznano ruchu") }
        if case .running(let secs, _, let dir, _) = ClockReader.track([R(pts: p0, cands: [c(8, 42, 0.8, 0.08)]), R(pts: p4, cands: [c(8, 38, 0.8, 0.08)])]) {
            guard secs == 8 * 60 + 38, dir == -1 else { fail("zegar w dół: \(secs) \(dir)") }
        } else { fail("zegar w dół: nie rozpoznano ruchu") }
        if case .stopped = ClockReader.track([R(pts: p0, cands: [c(8, 42, 0.8, 0.08)]), R(pts: p4, cands: [c(8, 42, 0.8, 0.08)])]) {} else { fail("zegar stojący nie został rozpoznany") }
        if case .single = ClockReader.track([R(pts: p0, cands: [c(8, 42, 0.8, 0.08)])]) {} else { fail("jedna klatka") }
        // najnowsza klatka bez belki (powtórka): liczą się dwie starsze
        if case .running(let secs, let pts, let dir, _) = ClockReader.track([R(pts: p0, cands: [c(39, 0, 0.1, 0.92)]), R(pts: p2, cands: [c(39, 2, 0.1, 0.92)]), R(pts: p4, cands: [])]) {
            guard secs == 39 * 60 + 2, pts == p2, dir == 1 else { fail("zegar ze starszych klatek: \(secs) \(dir)") }
        } else { fail("zegar ze starszych klatek nie został rozpoznany") }
        let t = ClockReader.candidates([ClockReader.Text(string: "6O:l2", x: 0.1, y: 0.9), ClockReader.Text(string: "LAL 98 BOS 101  4th 2:07", x: 0.5, y: 0.05), ClockReader.Text(string: "OO:ll", x: 0.5, y: 0.5)])
        guard t.count == 2, t[0].secs == 60 * 60 + 12, t[1].secs == 127 else { fail("kandydaci zegara: \(t.map { $0.secs })") }
    }
    // odniesienie: kanał ligi z innym meczem (zegar o kwadrans dalej) nie może zostać „najszybszym źródłem”
    guard lagReference([1000, 1004, 1031, 100]) == 1000, lagReference([]) == nil, lagReference([7]) == 7, lagReference([50, 900, 905]) == 900 else { fail("odniesienie opóźnień") }
    guard qualityPenalty(height: 1080, fps: 50) < qualityPenalty(height: 1080, fps: 25), qualityPenalty(height: 1080, fps: 25) < qualityPenalty(height: 720, fps: 50), qualityPenalty(height: 2160, fps: 50) == 0 else { fail("ocena jakości źródeł") }
    print(String(format: "porównanie źródeł: klatki kluczowe, świeżość źródła (7,0 s, ustalona po %.1f s), zegar z napisów – OK", settledAt))
    // c2) ten sam strumień z dwóch źródeł: klatki zgodne co do bajta; inny strumień: brak zgodnych
    do {
        let s1 = randStream(frames: 0..<200, seed: 5), s2 = randStream(frames: 0..<200, seed: 6)
        func hashed(_ st: [UInt8]) -> ProbeDemux { let x = ProbeDemux(); x.collectKeys = false; x.hashing = true; x.feed(Data(st)); return x }
        let a = hashed(s1), b = hashed(s1), c = hashed(s2)
        let same = matchFrames(a.hashes, b.hashes), other = matchFrames(a.hashes, c.hashes)
        guard a.hashes.count == 199, same.share > 0.99, same.offset != nil, same.samePts, other.share < 0.01, other.offset == nil else {
            fail("porównanie klatek źródeł: klatek \(a.hashes.count), ten sam strumień \(same.share), inny \(other.share)")
        }
        print("  porównanie klatek dwóch źródeł (ten sam strumień / inne kodowanie) – OK")
    }
    // d) pełny odczyt z obrazu (Vision): narysowany pasek wyniku
    let W = 1280, H = 720
    if let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.setFillColor(CGColor(red: 0.12, green: 0.38, blue: 0.16, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.10, alpha: 1)); ctx.fill(CGRect(x: 60, y: 640, width: 430, height: 52))
        func draw(_ t: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let a = NSAttributedString(string: t, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                               NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
        }
        draw("BAR  1 - 0  ATM    67:12", 76, 655, 30)
        draw("Transmisja od 20:45", 420, 80, 34)
        if let img = ctx.makeImage() {
            let r = ClockReader.read(img, expected: second)
            if r.seen.isEmpty { print("  odczyt zegara z obrazu: rozpoznawanie napisów niedostępne na maszynie budującej – pominięto") }
            else {
                guard r.secs == 67 * 60 + 12 else { fail("odczyt zegara z obrazu: \(String(describing: r.secs)), rozpoznane napisy: \(r.seen)") }
                print("  odczyt zegara z obrazu (Vision): 67:12 – OK, rozpoznane napisy: \(r.seen)")
            }
            // obraz z przeplotem: co druga linia pusta (z klatki kluczowej dekoduje się jedno półpole) – zegar nadal ma być czytelny
            if !r.seen.isEmpty, let raw = ctx.data {
                let px = raw.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * H)
                for y in stride(from: 1, to: H, by: 2) { memset(px + y * ctx.bytesPerRow, 235, ctx.bytesPerRow) }
                guard let striped = ctx.makeImage() else { fail("obraz z przeplotem: nie udało się utworzyć") }
                guard ClockReader.oneField(striped) != nil else { fail("obraz z przeplotem nie został rozpoznany") }
                let r2 = ClockReader.read(striped, expected: second)
                guard r2.secs == 67 * 60 + 12 else { fail("zegar z obrazu z przeplotem: \(String(describing: r2.secs)), napisy: \(r2.seen)") }
                print("  odczyt zegara z obrazu z przeplotem (jedno półpole) – OK")
            }
        }
    }
}
// 9b. Przerwa w obrazie (dostawca przestał wysyłać na 10 s): odcinki nie obejmują przerwy, TARGETDURATION nie rośnie
for (name, second) in [("z klatką kluczową po przerwie", 450..<700), ("w środku grupy klatek po przerwie", 460..<700)] {
    gen += 1
    h.reset(gen: gen)
    let s = randStream(frames: 0..<200, seed: 31) + randStream(frames: second, seed: 32)
    var i = 0
    while i < s.count { let e = min(s.count, i + 188 * (1 + rng.int(60))); h.feed(Data(s[i..<e]), gen: gen); i = e }
    guard let pl = h.playlist(gen: gen) else { fail("przerwa w obrazie (\(name)): lista nie powstała") }
    guard h.targetDuration <= 2 else { fail("przerwa w obrazie (\(name)): EXT-X-TARGETDURATION wzrosła do \(h.targetDuration)") }
    // nieciągłość: w pokazanej części listy albo policzona w EXT-X-DISCONTINUITY-SEQUENCE (gdy odcinek z nią jest już przed oknem listy)
    guard pl.contains("#EXT-X-DISCONTINUITY\n") || !pl.contains("#EXT-X-DISCONTINUITY-SEQUENCE:0\n") else { fail("przerwa w obrazie (\(name)): brak nieciągłości w liście") }
    print("przerwa w obrazie \(name): odcinek docelowy \(h.targetDuration) s, nieciągłość – OK")
}

// 10. Wydarzenia: ten sam mecz w różnych zapisach
do {
    func same(_ a: String, _ b: String, _ dt: Double = 0) -> Bool { sameMatchTitles(a, b, dt: dt) }
    let cases: [(String, String, Double, Bool)] = [
        ("Piłka nożna - Puchar Polski - 1/8 finału: Bruk - Bet Termalica Nieciecza - Jagiellonia Białystok", "Bruk-Bet Termalica – Jagiellonia", 900, true),
        ("FC Barcelona – Atlético Madrid", "Piłka nożna - LaLiga: FC Barcelona - Atletico Madryt", 300, true),
        ("Bayern Munich – Borussia Dortmund", "Bayern Monachium - Borussia Dortmund", 0, true),
        ("Liverpool – Manchester City", "Manchester City - Liverpool FC", 0, true),
        ("Piłka nożna - Ekstraklasa - Legia - Lech", "Legia Warszawa - Lech Poznań", 600, true),
        ("PSG - Bayern Monachium", "PSG – Bayern Munich", 0, true),
        ("Manchester City – Arsenal", "Manchester United – Arsenal", 0, false),
        ("Real Madrid – Getafe", "Real Betis – Sevilla", 0, false),
        ("Legia Warszawa - Lech Poznań", "Legia Warszawa - Lech Poznań", 6 * 3600, false),
        ("Formuła 1: Grand Prix Abu Zabi", "Formuła 1: Grand Prix Abu Zabi", 600, true),
        ("Formuła 1: Grand Prix Abu Zabi", "Formuła 1: Grand Prix Kataru", 600, false),
    ]
    for (a, b, dt, want) in cases where same(a, b, dt) != want { fail("ten sam mecz: „\(a)” / „\(b)” → \(!want), oczekiwano \(want)") }
    guard let t = matchTeams("Piłka nożna - Ekstraklasa - Legia - Lech"), t.0.contains("legia"), t.1.contains("lech") else { fail("drużyny z tytułu z nazwą rozgrywek") }
    guard let u = matchTeams("Puchar Polski: Bruk - Bet Termalica - Jagiellonia"), u.0.contains("bruk-bet termalica"), u.1.contains("jagiellonia") else { fail("drużyny z nazwą z łącznikiem: \(String(describing: matchTeams("Puchar Polski: Bruk - Bet Termalica - Jagiellonia")))") }
    print("wydarzenia: łączenie pozycji tego samego meczu (\(cases.count) przypadków) – OK")
}
print("WSZYSTKIE TESTY ZALICZONE")
