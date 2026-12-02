import Foundation
import Darwin

// Test odporności parsera strumienia TS (HLS.swift) – kompilowany na maszynie budującej razem z HLS.swift:
//   swiftc -O tvos/Sources/HLS.swift tvos/Tests/main.swift -o hlsfuzz && ./hlsfuzz
// Najpierw poprawny strumień (H.264 + AAC), potem tysiące uszkodzonych wariantów. Każdy błąd zakresu / pustej wartości
// kończy program błędem – CI wtedy przerywa budowanie, zanim wersja trafi na Apple TV.

func dlog(_ tag: String, _ text: String) {}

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
