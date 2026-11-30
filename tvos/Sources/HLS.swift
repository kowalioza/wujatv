import Foundation

/// Lokalny HLS dla systemowego odtwarzacza Apple (AVPlayer): strumień TS od dostawcy jest cięty na odcinki
/// zaczynające się od klatki kluczowej i podawany jako lista odtwarzania „na żywo”. AVPlayer dekoduje sprzętowo
/// (także obraz z przeplotem), a cała nasza logika połączenia z dostawcą zostaje bez zmian.
final class HLS {
    static let shared = HLS()
    struct Seg { let seq: Int; let data: Data; let dur: Double; let disc: Bool }

    private let lock = NSLock()
    private var segs: [Seg] = []
    private var bytes = 0
    private var gen = -1
    private var nextSeq = 0
    private var discRemoved = 0
    private var targetDur = 2
    /// ile sekund od końca listy ma zacząć odtwarzacz (zapas docelowy)
    var startOffset: Double = 6

    // budowany odcinek
    private var cur = Data()
    private var pat: Data?
    private var pmt: Data?
    private var pmtPid = -1
    private var videoPid = -1
    private var videoType = 0
    private var pmtSeen = false
    private var started = false
    private var segStart: Int64 = -1
    private var segWall = Date()
    private var firstAt: Date?
    private var pendingDisc = false
    private(set) var info = ""
    private var avOK: Bool?
    /// Czy systemowy odtwarzacz Apple obsłuży ten kanał (nil = jeszcze nie wiadomo). Decyduje tabela strumieni (PMT):
    /// obraz H.264/HEVC i dźwięk AAC, AC-3, E-AC-3 lub MPEG; reszta (np. AC-3 w wersji DVB, obraz MPEG-2) idzie przez VLC.
    var avCompatible: Bool? { lock.lock(); defer { lock.unlock() }; return avOK }
    var codecName: String { lock.lock(); defer { lock.unlock() }; return videoType == 0x24 ? "HEVC" : videoType == 0x1B ? "H.264" : videoType == 0x02 || videoType == 0x01 ? "MPEG-2" : "" }
    var describe: String { lock.lock(); defer { lock.unlock() }; return info }

    func reset(gen g: Int) {
        lock.lock(); defer { lock.unlock() }
        segs.removeAll(); bytes = 0; gen = g; nextSeq = 0; discRemoved = 0; targetDur = 2
        cur.removeAll(); pat = nil; pmt = nil; pmtPid = -1; videoPid = -1; videoType = 0; pmtSeen = false
        started = false; segStart = -1; firstAt = nil; pendingDisc = false; info = ""; avOK = nil
    }

    /// Po ponownym połączeniu bez wspólnego fragmentu – następny odcinek dostaje znacznik nieciągłości.
    func discontinuity(gen g: Int) {
        lock.lock(); defer { lock.unlock() }
        guard g == gen else { return }
        pendingDisc = true
    }

    var totalDuration: Double { lock.lock(); defer { lock.unlock() }; return segs.reduce(0) { $0 + $1.dur } }
    var count: Int { lock.lock(); defer { lock.unlock() }; return segs.count }
    var targetDuration: Int { lock.lock(); defer { lock.unlock() }; return targetDur }
    /// Czy lista jest już dość długa, żeby punkt startu (odległość od nadawania) się w niej mieścił.
    var startReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return segs.reduce(0) { $0 + $1.dur } >= max(startOffset, Double(targetDur) + 1.5) + 0.3
    }

    func segment(gen g: Int, seq: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard g == gen else { return nil }
        return segs.first { $0.seq == seq }?.data
    }

    func playlist(gen g: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard g == gen, let first = segs.first else { return nil }
        // Znacznik startu tylko wtedy, gdy na pewno mieści się w liście – inaczej odtwarzacz Apple odrzuca kanał
        // („START-TIME is too close to live”); wtedy pozycję ustawia jednorazowy przeskok po starcie.
        let total = segs.reduce(0) { $0 + $1.dur }
        let off = max(startOffset, 1.5)
        _ = total
        let startTag = "#EXT-X-START:TIME-OFFSET=-\(String(format: "%.1f", max(off, Double(targetDur) + 1.5))),PRECISE=NO\n"
        var s = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(targetDur)\n#EXT-X-MEDIA-SEQUENCE:\(first.seq)\n#EXT-X-DISCONTINUITY-SEQUENCE:\(discRemoved)\n" + startTag
        for x in segs {
            if x.disc { s += "#EXT-X-DISCONTINUITY\n" }
            s += String(format: "#EXTINF:%.3f,\n", x.dur) + "\(x.seq).ts\n"
        }
        return s
    }

    private func close(_ dur: Double) {
        guard cur.count > 188 * 3 else { return }
        let d = max(0.2, min(dur, 15))
        segs.append(Seg(seq: nextSeq, data: cur, dur: d, disc: pendingDisc))
        nextSeq += 1; bytes += cur.count; pendingDisc = false
        targetDur = max(targetDur, Int(d.rounded(.up)))
        while (bytes > 90 << 20 || segs.count > 60), segs.count > 4 {
            let r = segs.removeFirst(); bytes -= r.data.count
            if r.disc { discRemoved += 1 }
        }
        cur = Data()
        if let p = pat { cur.append(p) }
        if let p = pmt { cur.append(p) }
        segWall = Date()
    }

    func feed(_ data: Data, gen g: Int) {
        lock.lock(); defer { lock.unlock() }
        guard g == gen else { return }
        if firstAt == nil { firstAt = Date() }
        data.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            let n = all.count / 188 * 188
            var i = 0
            while i < n {
                let p = UnsafeRawBufferPointer(rebasing: all[i..<(i + 188)])
                i += 188
                if p[0] != 0x47 { continue }
                let pid = (Int(p[1] & 0x1F) << 8) | Int(p[2])
                let pusi = p[1] & 0x40 != 0
                let afc = Int(p[3] >> 4) & 3
                var off = 4
                if afc & 2 != 0 { off = 5 + Int(p[4]) }
                let hasPayload = afc & 1 != 0 && off < 188

                if pid == 0 && pusi && hasPayload {
                    pat = Data(p)
                    let t = off + 1 + Int(p[off])
                    if t + 12 <= 188, p[t] == 0 {
                        let sl = (Int(p[t + 1] & 0x0F) << 8) | Int(p[t + 2])
                        var j = t + 8
                        let end = min(t + 3 + sl - 4, 188)
                        while j + 4 <= end {
                            let prog = (Int(p[j]) << 8) | Int(p[j + 1])
                            if prog != 0 { pmtPid = (Int(p[j + 2] & 0x1F) << 8) | Int(p[j + 3]); break }
                            j += 4
                        }
                    }
                } else if pid == pmtPid && pusi && hasPayload {
                    pmt = Data(p)
                    let t = off + 1 + Int(p[off])
                    if t + 12 <= 188, p[t] == 2 {
                        let sl = (Int(p[t + 1] & 0x0F) << 8) | Int(p[t + 2])
                        let pil = (Int(p[t + 10] & 0x0F) << 8) | Int(p[t + 11])
                        var j = t + 12 + pil
                        let end = min(t + 3 + sl - 4, 188)
                        var v = -1, vt = 0
                        var types: [String] = []
                        var audioOK = false, audioAny = false
                        while j + 5 <= end {
                            let st = Int(p[j])
                            let epid = (Int(p[j + 1] & 0x1F) << 8) | Int(p[j + 2])
                            let el = (Int(p[j + 3] & 0x0F) << 8) | Int(p[j + 4])
                            types.append(String(format: "0x%02X", st))
                            if st == 0x0F || st == 0x81 || st == 0x87 || st == 0x03 || st == 0x04 { audioOK = true; audioAny = true }
                            else if st == 0x06 || st == 0x11 || st == 0x82 || st == 0x85 { audioAny = true }
                            if v < 0 && (st == 0x1B || st == 0x24 || st == 0x02 || st == 0x01) { v = epid; vt = st }
                            j += 5 + el
                        }
                        if !pmtSeen {
                            pmtSeen = true
                            info = "strumienie: " + types.joined(separator: ", ") + (v < 0 ? " (bez obrazu)" : vt == 0x24 ? " (obraz HEVC)" : vt == 0x1B ? " (obraz H.264)" : " (obraz MPEG-2)")
                        }
                        if v >= 0 { videoPid = v; videoType = vt }
                        if avOK == nil {
                            // HEVC w strumieniu TS odtwarzacz Apple odrzuca (sprawdzone w raporcie) – takie kanały od razu idą przez VLC
                            avOK = (v < 0 || vt == 0x1B) && (audioOK || !audioAny)
                            info += avOK! ? " → odtwarzacz Apple" : " → VLC (format nieobsługiwany przez odtwarzacz Apple)"
                        }
                    }
                }

                guard pat != nil, pmt != nil else { continue }

                if videoPid < 0 {
                    // kanał bez obrazu (radio): cięcie co 4 s zegara
                    if !started { started = true; cur = Data(); cur.append(pat!); cur.append(pmt!); segWall = Date() }
                    if pusi && Date().timeIntervalSince(segWall) >= 4 { close(Date().timeIntervalSince(segWall)) }
                    cur.append(contentsOf: p)
                    continue
                }

                if pid == videoPid && pusi && hasPayload && off + 14 < 188 && p[off] == 0 && p[off + 1] == 0 && p[off + 2] == 1 {
                    let flags = p[off + 7]
                    var ts: Int64 = -1
                    func rd(_ o: Int) -> Int64 {
                        (Int64(p[o] >> 1) & 7) << 30 | Int64(p[o + 1]) << 22 | Int64(p[o + 2] >> 1) << 15 | Int64(p[o + 3]) << 7 | Int64(p[o + 4] >> 1)
                    }
                    if flags & 0xC0 == 0xC0 && off + 19 <= 188 { ts = rd(off + 14) } else if flags & 0x80 != 0 { ts = rd(off + 9) }
                    var key = afc & 2 != 0 && p[4] > 0 && p[5] & 0x40 != 0
                    if !key {
                        var k = off + 9 + Int(p[off + 8])
                        while k + 4 < 188 {
                            if p[k] == 0 && p[k + 1] == 0 && p[k + 2] == 1 {
                                let b = p[k + 3]
                                if videoType == 0x1B { let t = b & 0x1F; if t == 5 || t == 7 { key = true; break } }
                                else if videoType == 0x24 { let t = (b >> 1) & 0x3F; if (16...21).contains(t) || (32...34).contains(t) { key = true; break } }
                                else if b == 0xB3 { key = true; break }
                                k += 3
                            } else { k += 1 }
                        }
                    }
                    if !started {
                        if key || Date().timeIntervalSince(firstAt ?? Date()) > 3 {
                            started = true
                            cur = Data(); cur.append(pat!); cur.append(pmt!)
                            segStart = ts; segWall = Date()
                        }
                    } else if ts >= 0 && segStart >= 0 {
                        var diff = ts - segStart
                        if diff < -(Int64(1) << 32) { diff += Int64(1) << 33 }
                        let dur = Double(diff) / 90000
                        if dur < -0.5 || dur > 30 {
                            // skok znaczników czasu – zamykamy odcinek i oznaczamy nieciągłość
                            close(max(0.5, min(Date().timeIntervalSince(segWall), 10)))
                            pendingDisc = true
                            segStart = ts
                        } else if (key && dur >= 1.0) || dur >= 10 {
                            close(dur)
                            segStart = ts
                        }
                    } else if ts >= 0 { segStart = ts }
                }
                if started {
                    cur.append(contentsOf: p)
                    if cur.count > 48 << 20 { close(max(1, min(Date().timeIntervalSince(segWall), 10))) }
                }
            }
        }
    }
}
