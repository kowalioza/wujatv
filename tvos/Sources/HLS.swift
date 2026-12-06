import Foundation

/// Lokalny HLS dla systemowego odtwarzacza Apple (AVPlayer): strumień TS od dostawcy jest cięty na odcinki
/// zaczynające się od klatki kluczowej i podawany jako lista odtwarzania „na żywo”. AVPlayer dekoduje sprzętowo
/// (także obraz z przeplotem), a cała nasza logika połączenia z dostawcą zostaje bez zmian.
final class HLS {
    static let shared = HLS()
    struct Seg { let seq: Int; let data: Data; let dur: Double; let disc: Bool; let pos: Double }

    private let lock = NSLock()
    private var segs: [Seg] = []
    private var heldDur = 0.0
    private var bytes = 0
    private var gen = -1
    private var nextSeq = 0
    private var discRemoved = 0
    private var targetDur = 2
    /// Oś czasu obrazu do pomiaru zapasu: każdy odcinek dostaje w liście znacznik daty (EXT-X-PROGRAM-DATE-TIME) =
    /// `base` + suma długości wszystkich wcześniejszych odcinków. Odtwarzacz Apple podaje wtedy datę odtwarzanego miejsca
    /// (currentDate), a my wiemy, ile obrazu odebraliśmy już dalej – to jest prawdziwy zapas, niezależny od tego,
    /// jak odtwarzacz liczy koniec swojego zakresu.
    private var base = Date()
    /// odstępy między klatkami kluczowymi (s) – od nich zależy długość odcinków, a więc i minimalna odległość od nadawania
    private var lastKeyTs: Int64 = -1
    /// liczba klatek na sekundę liczona z czasów obrazu (po 100 kolejnych klatek) – dla obu odtwarzaczy
    private var fpsN = 0, fpsMin: Int64 = 0, fpsMax: Int64 = 0, fpsEst = 0.0
    var frameRate: Double { lock.lock(); defer { lock.unlock() }; return fpsEst }
    /// klatka obrazu, której początek nie zdradzał klatki kluczowej – sprawdzamy jeszcze jej kolejne pakiety
    private var lateScan = 0
    private var latePesAt = 0
    private var latePesTs: Int64 = -1
    /// przed startem pierwszego odcinka: pakiety bieżącej klatki (na wypadek, gdyby okazała się kluczowa dopiero w dalszym pakiecie)
    private var preStart = Data()
    private var gops: [Double] = []
    /// Rzadkie pełne klatki kluczowe (odstęp > 3,5 s): odcinki dla odtwarzacza Apple byłyby długie (do 10 s), a on trzyma
    /// rezerwę 3 odcinków – start trwał wtedy do 9 s, opóźnienie rosło do 30 s, a odtwarzacz zgłaszał „za blisko nadawania”.
    /// nil – jeszcze nie wiadomo.
    var longGop: Bool? {
        lock.lock(); defer { lock.unlock() }
        if let m = gops.max(), m > 3.5 { return true }
        if started, lastKeyTs >= 0, lastVideoTs >= 0 {
            var d = lastVideoTs - lastKeyTs
            if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
            if Double(d) / 90000 > 3.5 { return true }
        }
        return gops.count >= 2 ? false : nil
    }
    var gopInfo: String {
        lock.lock(); defer { lock.unlock() }
        guard !gops.isEmpty else { return "" }
        let avg = gops.reduce(0, +) / Double(gops.count)
        return String(format: "klatki kluczowe co %.1f s (najdłużej %.1f s), odcinki do %d s", avg, gops.max() ?? avg, targetDur)
    }
    private var mediaPos = 0.0
    private static let pdt: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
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
    /// obraz z przeplotem (z nagłówka SPS H.264); nil = jeszcze nie wiadomo
    private var interlaced: Bool?
    var isInterlaced: Bool? { lock.lock(); defer { lock.unlock() }; return interlaced }
    private var spsLogged = false
    private var audioPid = -1
    private var lastVideoTs: Int64 = -1
    private var audioChecked = 0
    private var audioOffCount = 0
    private var audioBrokenFlag = false
    /// true = dźwięk kanału jest u dostawcy uszkodzony (znaczniki czasu nie pasują do obrazu)
    var audioBroken: Bool { lock.lock(); defer { lock.unlock() }; return audioBrokenFlag }
    /// czy sprawdziliśmy już dość dźwięku, żeby ufać wynikowi
    var audioKnown: Bool { lock.lock(); defer { lock.unlock() }; return audioBrokenFlag || audioChecked >= 30 || audioPid < 0 && pmtSeen }
    private var probe: [UInt8] = []
    private var probeLeft = 0
    private var idrCount = 0
    private var softKeyCount = 0
    private var kindLogged = false
    /// true = strumień nie ma pełnych klatek kluczowych IDR (tylko „punkty wejścia”); nil = jeszcze nie wiadomo.
    /// Odtwarzacz Apple umie taki strumień odtwarzać tylko liniowo od początku listy – bez przeskoków i zmian tempa.
    var noIDR: Bool? { lock.lock(); defer { lock.unlock() }; return idrCount > 0 ? false : (softKeyCount >= 2 ? true : nil) }
    enum StartMode: String { case normal, head, full }
    /// normal – końcówka zapasu + znacznik startu od końca; head – krótka lista odtwarzana od pierwszego odcinka;
    /// full – cała lista od pierwszego odebranego odcinka (jak w starszych wersjach)
    var startMode: StartMode = .normal

    private func probeScan() {
        var k = 0
        while k + 4 < probe.count {
            if probe[k] == 0 && probe[k + 1] == 0 && probe[k + 2] == 1 {
                let t = probe[k + 3] & 0x1F
                if t == 7, !spsLogged, probe.count - k > 48 || probeLeft == 0, let il = HLS.spsInterlaced(Array(probe[(k + 4)...])) {
                    spsLogged = true; interlaced = il
                }
                if t == 5 || t == 1 {
                    if t == 5 { idrCount += 1 } else { softKeyCount += 1 }
                    probeLeft = 0; probe.removeAll(keepingCapacity: true)
                    if !kindLogged, idrCount > 0 || softKeyCount >= 2 {
                        kindLogged = true
                        dlog("obraz", (idrCount > 0 ? "klatki kluczowe: pełne (IDR)" : "klatki kluczowe: bez IDR (same punkty wejścia)") + (interlaced == true ? ", obraz z przeplotem" : interlaced == false ? ", obraz progresywny" : ""))
                    }
                    return
                }
                k += 3
            } else { k += 1 }
        }
    }
    /// Czy systemowy odtwarzacz Apple obsłuży ten kanał (nil = jeszcze nie wiadomo). Decyduje tabela strumieni (PMT):
    /// obraz H.264/HEVC i dźwięk AAC, AC-3, E-AC-3 lub MPEG; reszta (np. AC-3 w wersji DVB, obraz MPEG-2) idzie przez VLC.
    /// Czy SPS H.264 opisuje obraz z przeplotem (frame_mbs_only_flag = 0). nil – nie da się odczytać (np. listy skalowania).
    static func spsInterlaced(_ raw: [UInt8]) -> Bool? {
        var d: [UInt8] = []; d.reserveCapacity(raw.count)
        var zeros = 0
        for b in raw {
            if zeros >= 2 && b == 3 { zeros = 0; continue }
            d.append(b); zeros = b == 0 ? zeros + 1 : 0
        }
        var bit = 0
        func u(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n { guard bit / 8 < d.count else { return nil }; v = v << 1 | Int((d[bit / 8] >> (7 - UInt8(bit % 8))) & 1); bit += 1 }
            return v
        }
        func ue() -> Int? { var z = 0; while true { guard let b = u(1) else { return nil }; if b == 1 { break }; z += 1; if z > 31 { return nil } }; guard let r = u(z) else { return nil }; return (1 << z) - 1 + r }
        func se() -> Int? { guard let v = ue() else { return nil }; return v % 2 == 1 ? (v + 1) / 2 : -(v / 2) }
        guard let profile = u(8), u(16) != nil, ue() != nil else { return nil }
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            guard let cf = ue() else { return nil }
            if cf == 3 { guard u(1) != nil else { return nil } }
            guard ue() != nil, ue() != nil, u(1) != nil, let scaling = u(1) else { return nil }
            if scaling == 1 { return nil }
        }
        guard ue() != nil, let poc = ue() else { return nil }
        if poc == 0 { guard ue() != nil else { return nil } }
        else if poc == 1 {
            guard u(1) != nil, se() != nil, se() != nil, let n = ue(), n < 256 else { return nil }
            for _ in 0..<n { guard se() != nil else { return nil } }
        }
        guard ue() != nil, u(1) != nil, ue() != nil, ue() != nil, let frameOnly = u(1) else { return nil }
        return frameOnly == 0
    }

    var avCompatible: Bool? { lock.lock(); defer { lock.unlock() }; return avOK }
    var codecName: String { lock.lock(); defer { lock.unlock() }; return videoType == 0x24 ? "HEVC" : videoType == 0x1B ? "H.264" : videoType == 0x02 || videoType == 0x01 ? "MPEG-2" : "" }
    var describe: String { lock.lock(); defer { lock.unlock() }; return info }

    // --- miernik napływu: ile sekund obrazu przyszło (z czasów klatek), ile odcinków zamknięto i jak długo trwały przerwy ---
    private var flowMaxTs: Int64 = -1
    private var gapSplits = 0
    private var flowTicks: Int64 = 0
    private var flowCloses = 0
    private var flowMaxWait = 0.0
    private var flowMaxSeg = 0.0
    private var flowLastClose = Date.distantPast
    /// Odczyt i wyzerowanie miernika (wołane co kilkanaście sekund).
    func flowSample() -> (media: Double, closes: Int, maxWait: Double, maxSeg: Double) {
        lock.lock(); defer { lock.unlock() }
        // trwająca przerwa od ostatniego zamknięcia też się liczy
        let open = flowLastClose == .distantPast ? 0 : Date().timeIntervalSince(flowLastClose)
        let r = (Double(flowTicks) / 90000, flowCloses, max(flowMaxWait, open), flowMaxSeg)
        flowTicks = 0; flowCloses = 0; flowMaxWait = 0; flowMaxSeg = 0
        return r
    }

    func reset(gen g: Int) {
        lock.lock(); defer { lock.unlock() }
        flowMaxTs = -1; gapSplits = 0; flowTicks = 0; flowCloses = 0; flowMaxWait = 0; flowMaxSeg = 0; flowLastClose = .distantPast
        interlaced = nil; spsLogged = false; floorSeq = nil; audioPid = -1; lastVideoTs = -1; audioChecked = 0; audioOffCount = 0; audioBrokenFlag = false; probe = []; probeLeft = 0; idrCount = 0; softKeyCount = 0; kindLogged = false; startMode = .normal; segs.removeAll(); bytes = 0; heldDur = 0; gen = g; nextSeq = 0; discRemoved = 0; targetDur = 2; base = Date(); mediaPos = 0; lastKeyTs = -1; gops = []; fpsN = 0; fpsEst = 0; lateScan = 0; latePesAt = 0; latePesTs = -1; preStart = Data()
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
    /// Prawdziwy zapas (s): ile obrazu odebraliśmy już za miejscem, które odtwarzacz Apple właśnie pokazuje
    /// (`playDate` = AVPlayerItem.currentDate()). Liczy się także odcinek jeszcze niezamknięty. nil – brak danych.
    func realCushion(playDate: Date, gen g: Int) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard g == gen, !segs.isEmpty else { return nil }
        var newest = mediaPos
        if started {
            if videoPid >= 0, segStart >= 0, lastVideoTs >= 0 {
                var d = lastVideoTs - segStart
                if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                let s = Double(d) / 90000
                if s > 0 && s < 30 { newest += s }
            } else if videoPid < 0 { newest += min(15, Date().timeIntervalSince(segWall)) }
        }
        let played = playDate.timeIntervalSince(base)
        guard played.isFinite, played > -5 else { return nil }
        return max(0, newest - played)
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return segs.count }
    /// Nowe otwarcie odtwarzacza: lista znów zaczyna się blisko nadawania.
    func resetFloor() { lock.lock(); floorSeq = nil; lock.unlock() }
    var heldMB: Double { lock.lock(); defer { lock.unlock() }; return Double(bytes) / 1_048_576 }
    var targetDuration: Int { lock.lock(); defer { lock.unlock() }; return targetDur }
    /// typowa długość odcinka teraz (najdłuższy z ostatnich 8) – w przeciwieństwie do targetDuration nie rośnie na stałe
    /// po jednym dłuższym odcinku
    var recentSegDur: Double { lock.lock(); defer { lock.unlock() }; return segs.suffix(8).map { $0.dur }.max() ?? Double(targetDur) }
    /// Czy lista jest już dość długa, żeby punkt startu (odległość od nadawania) się w niej mieścił.
    var startReady: Bool {
        lock.lock(); defer { lock.unlock() }
        let total = segs.reduce(0) { $0 + $1.dur }
        return startMode == .head ? total >= headNeed : total >= Double(targetDur) + 1.8
    }

    func segment(gen g: Int, seq: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard g == gen else { return nil }
        return segs.first { $0.seq == seq }?.data
    }

    /// Pierwszy odcinek pokazywany odtwarzaczowi. Serwer dostawcy na starcie wysyła naraz kilkanaście sekund zapasu;
    /// gdyby lista zawierała to wszystko, odtwarzacz Apple zaczynał ~18 s za nadawaniem i musiał potem przeskakiwać
    /// (przy tym potrafił zostać z czarnym obrazem). Dlatego od pierwszej listy podajemy tylko końcówkę: zapas docelowy + 1 odcinek.
    private var floorSeq: Int?
    private var lastCloseAt = Date.distantPast
    var settled: Bool { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastCloseAt) > 0.3 }
    /// tryb „head”: ile sekund ma mieć lista na starcie (odtwarzacz zaczyna od jej początku, więc to jest opóźnienie)
    private var headNeed: Double { max(3.0, Double(targetDur) * 1.5 + 0.5) }

    func playlist(gen g: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard g == gen, !segs.isEmpty else { return nil }
        let td = Double(targetDur)
        // gdy serwer przysłał na start mniej niż zapas docelowy, zaczynamy z tym, co jest (resztę zapasu odtwarzacz dobierze wolniejszym tempem)
        let total = segs.reduce(0) { $0 + $1.dur }
        let off = max(td + 1.5, min(max(startOffset, td + 1.5), total - 0.5))
        if floorSeq == nil {
            var acc = 0.0, pick = segs.first!.seq
            let need = startMode == .head ? headNeed : off + td
            if startMode != .full { for x in segs.reversed() { acc += x.dur; pick = x.seq; if acc >= need { break } } }
            floorSeq = pick
        }
        let shown = segs.filter { $0.seq >= (floorSeq ?? 0) }
        guard let first = shown.first else { return nil }
        let discSkipped = segs.filter { $0.seq < first.seq && $0.disc }.count
        let startTag = startMode == .head ? "#EXT-X-START:TIME-OFFSET=0,PRECISE=NO\n" : "#EXT-X-START:TIME-OFFSET=-\(String(format: "%.1f", off)),PRECISE=NO\n"
        var s = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(targetDur)\n#EXT-X-MEDIA-SEQUENCE:\(first.seq)\n#EXT-X-DISCONTINUITY-SEQUENCE:\(discRemoved + discSkipped)\n" + startTag
        for x in shown {
            if x.disc { s += "#EXT-X-DISCONTINUITY\n" }
            s += "#EXT-X-PROGRAM-DATE-TIME:" + HLS.pdt.string(from: base.addingTimeInterval(x.pos)) + "\n"
            s += String(format: "#EXTINF:%.3f,\n", x.dur) + "\(x.seq).ts\n"
        }
        return s
    }

    private func close(_ dur: Double) {
        guard cur.count > 188 * 3 else { return }
        lateScan = 0   // po zamknięciu odcinka zapamiętane miejsce w budowanym odcinku jest już nieaktualne
        let d = max(0.2, min(dur, 15))
        segs.append(Seg(seq: nextSeq, data: cur, dur: d, disc: pendingDisc, pos: mediaPos))
        mediaPos += d
        nextSeq += 1; bytes += cur.count; pendingDisc = false; lastCloseAt = Date()
        if flowLastClose != .distantPast { flowMaxWait = max(flowMaxWait, lastCloseAt.timeIntervalSince(flowLastClose)) }
        flowLastClose = lastCloseAt; flowCloses += 1; flowMaxSeg = max(flowMaxSeg, d)
        // EXT-X-TARGETDURATION: długość odcinka zaokrąglona do najbliższej całości (tak każe specyfikacja HLS).
        // Wcześniej w górę: odcinek 2,04 s podnosił ją na stałe do 3, a odtwarzacz Apple trzyma rezerwę 3 × ta wartość.
        targetDur = max(targetDur, Int(d.rounded()))
        // ostatnie ~50 s (więcej niż największy zapas odtwarzacza Apple) i najwyżej 64 MB – wcześniej do 90 MB przy 4K
        heldDur += d
        while (bytes > 64 << 20 || segs.count > 60 || heldDur > 50), segs.count > 4 {
            let r = segs.removeFirst(); bytes -= r.data.count; heldDur -= r.dur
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
                        var apid = -1
                        while j + 5 <= end {
                            let st = Int(p[j])
                            let epid = (Int(p[j + 1] & 0x1F) << 8) | Int(p[j + 2])
                            let el = (Int(p[j + 3] & 0x0F) << 8) | Int(p[j + 4])
                            types.append(String(format: "0x%02X", st))
                            if st == 0x0F || st == 0x81 || st == 0x87 || st == 0x03 || st == 0x04 { audioOK = true; audioAny = true; if apid < 0 { apid = epid } }
                            else if st == 0x06 || st == 0x11 || st == 0x82 || st == 0x85 { audioAny = true }
                            if v < 0 && (st == 0x1B || st == 0x24 || st == 0x02 || st == 0x01) { v = epid; vt = st }
                            j += 5 + el
                        }
                        if !pmtSeen {
                            pmtSeen = true
                            info = "strumienie: " + types.joined(separator: ", ") + (v < 0 ? " (bez obrazu)" : vt == 0x24 ? " (obraz HEVC)" : vt == 0x1B ? " (obraz H.264)" : " (obraz MPEG-2)")
                        }
                        if v >= 0 { videoPid = v; videoType = vt }
                        audioPid = apid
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
                    // Przerwa w obrazie (brak klatek przez ponad 1,5 s czasu obrazu – dostawca przestał wysyłać, a po ponownym
                    // połączeniu nadaje dalej): odcinek kończymy na ostatniej klatce przed przerwą, a następny zaczynamy
                    // z nieciągłością. Dotąd taki odcinek obejmował całą przerwę (np. 10 s) i na stałe podnosił
                    // EXT-X-TARGETDURATION – odtwarzacz Apple trzymał się potem ponad 30 s od nadawania do końca oglądania (raport 3.20.0).
                    if ts >= 0, started, segStart >= 0, flowMaxTs >= 0 {
                        var jump = ts - flowMaxTs
                        if jump < -(Int64(1) << 32) { jump += Int64(1) << 33 }
                        if jump > 135_000 && jump < 90000 * 30 {
                            var span = flowMaxTs - segStart
                            if span < -(Int64(1) << 32) { span += Int64(1) << 33 }
                            close(Double(max(0, span)) / 90000 + 0.04)
                            pendingDisc = true
                            segStart = ts
                            gapSplits += 1
                            if gapSplits <= 3 || gapSplits % 20 == 0 {
                                dlog("obraz", String(format: "przerwa w obrazie %.1f s – odcinek zamknięty przed przerwą, dalej z nieciągłością (zamiast odcinka obejmującego przerwę)", Double(jump) / 90000))
                            }
                        }
                    }
                    if ts >= 0 { lastVideoTs = ts }
                    if ts >= 0 {
                        // przyrost najpóźniejszego czasu obrazu (klatki przychodzą w kolejności dekodowania, więc liczymy tylko postęp)
                        if flowMaxTs < 0 { flowMaxTs = ts } else {
                            var fd = ts - flowMaxTs
                            if fd < -(Int64(1) << 32) { fd += Int64(1) << 33 }
                            if fd > 0 { if fd < 90000 * 5 { flowTicks += fd }; flowMaxTs = ts }
                            else if fd < -90000 * 5 { flowMaxTs = ts }   // skok czasu wstecz (nowe odliczanie u nadawcy)
                        }
                    }
                    if ts >= 0 {
                        if fpsN == 0 { fpsMin = ts; fpsMax = ts } else { if ts < fpsMin { fpsMin = ts }; if ts > fpsMax { fpsMax = ts } }
                        fpsN += 1
                        if fpsN >= 100 {
                            let span = Double(fpsMax - fpsMin) / 90000
                            if span > 1.2 && span < 6 { let f = Double(fpsN - 1) / span; fpsEst = fpsEst == 0 ? f : fpsEst * 0.7 + f * 0.3 }
                            fpsN = 0
                        }
                    }
                    // Część kanałów ma przed klatką kluczową długie nagłówki (SEI itp.) – znacznik IDR/SPS wypada dopiero
                    // w dalszych pakietach (nagłówki SEI potrafią mieć ponad 1 KB). Wtedy odcinek nie był cięty i miał 4 s zamiast 2 s, a to podnosiło
                    // na stałe rezerwę odtwarzacza Apple (3 × najdłuższy odcinek). Sprawdzamy więc jeszcze 12 kolejnych pakietów (ok. 2 KB).
                    lateScan = (!key && (videoType == 0x1B || videoType == 0x24)) ? 12 : 0
                    latePesAt = cur.count; latePesTs = ts
                    preStart = (started || lateScan == 0) ? Data() : Data(p)
                    if key && ts >= 0 {
                        if lastKeyTs >= 0 {
                            var d = ts - lastKeyTs
                            if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            let g = Double(d) / 90000
                            if g > 0.2 && g < 30 {
                                gops.append(g); if gops.count > 12 { gops.removeFirst() }
                                if gops.count == 3 {
                                    let avg = gops.reduce(0, +) / 3
                                    dlog("obraz", String(format: "klatki kluczowe co %.1f s (najdłużej %.1f s)", avg, gops.max() ?? avg) + (avg > 3.5 ? " – długie odcinki: odtwarzacz Apple musi trzymać się dalej od nadawania" : ""))
                                }
                            }
                        }
                        lastKeyTs = ts
                    }
                    // klatka kluczowa: sprawdzamy w jej pierwszych pakietach, czy to pełna klatka IDR, czy tylko punkt wejścia bez IDR
                    if key && videoType == 0x1B { probe = Array(p[off...]); probeLeft = 4; probeScan() }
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
                // Kontrola zgodności czasu dźwięku i obrazu: u dostawcy zdarzają się kanały, w których znaczniki czasu dźwięku
                // są o kilkanaście minut przesunięte względem obrazu (zmierzone na próbce) – żaden odtwarzacz nie zagra wtedy dźwięku.
                if pid == audioPid && pusi && hasPayload && off + 14 < 188 && p[off] == 0 && p[off + 1] == 0 && p[off + 2] == 1 && p[off + 7] & 0x80 != 0 && lastVideoTs >= 0 {
                    let a = (Int64(p[off + 9] >> 1) & 7) << 30 | Int64(p[off + 10]) << 22 | Int64(p[off + 11] >> 1) << 15 | Int64(p[off + 12]) << 7 | Int64(p[off + 13] >> 1)
                    var d = a - lastVideoTs
                    if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                    let sec = Double(d) / 90000
                    audioChecked += 1
                    if abs(sec) > 10 { audioOffCount += 1 } else { audioOffCount = 0 }
                    if audioOffCount >= 25, !audioBrokenFlag {
                        audioBrokenFlag = true
                        dlog("dźwięk", String(format: "dostawca nadaje ten kanał z rozjechanym dźwiękiem: czas dźwięku różni się od obrazu o %.0f s – dźwięku nie da się odtworzyć", sec))
                    }
                }
                if pid == videoPid && !pusi && hasPayload && lateScan > 0 {
                    lateScan -= 1
                    var found = false
                    var k = off
                    while k + 4 < 188 && !found {
                        if p[k] == 0 && p[k + 1] == 0 && p[k + 2] == 1 {
                            let b = p[k + 3]
                            if videoType == 0x1B { let t = b & 0x1F; found = t == 5 || t == 7; if t == 5 { idrCount += 1 } }
                            else { let t = (b >> 1) & 0x3F; found = (16...21).contains(t) || (32...34).contains(t) }
                            k += 3
                        } else { k += 1 }
                    }
                    if found && !started {
                        // pierwszy odcinek zaczyna się od tej klatki (wcześniej start czekał do 3 s na „widoczną” klatkę kluczową)
                        lateScan = 0
                        if latePesTs >= 0, !preStart.isEmpty, let pa = pat, let pm = pmt {
                            started = true
                            cur = Data(); cur.append(pa); cur.append(pm); cur.append(preStart)
                            segStart = latePesTs; segWall = Date(); lastKeyTs = latePesTs
                        }
                        preStart = Data()
                    } else if !found && !started {
                        preStart.append(contentsOf: p)
                    } else if found {
                        lateScan = 0
                        if latePesTs >= 0 && segStart >= 0 && latePesAt > 188 * 3 && latePesAt <= cur.count {
                            var diff = latePesTs - segStart
                            if diff < -(Int64(1) << 32) { diff += Int64(1) << 33 }
                            let dur = Double(diff) / 90000
                            if dur >= 1.0 && dur <= 30 {
                                // cięcie dokładnie przed początkiem tej klatki
                                let rest = cur.subdata(in: latePesAt..<cur.count)
                                cur = Data(cur.prefix(latePesAt))
                                close(dur)
                                cur.append(rest)
                                segStart = latePesTs
                            }
                        }
                        if lastKeyTs >= 0 && latePesTs >= 0 {
                            var d = latePesTs - lastKeyTs
                            if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            let g = Double(d) / 90000
                            if g > 0.2 && g < 30 { gops.append(g); if gops.count > 12 { gops.removeFirst() } }
                        }
                        if latePesTs >= 0 { lastKeyTs = latePesTs }
                    }
                }
                if pid == videoPid && !pusi && hasPayload && probeLeft > 0 {
                    probe.append(contentsOf: p[off...]); probeLeft -= 1; probeScan()
                }
                if started {
                    cur.append(contentsOf: p)
                    if cur.count > 48 << 20 { close(max(1, min(Date().timeIntervalSince(segWall), 10))) }
                }
            }
        }
    }
}
