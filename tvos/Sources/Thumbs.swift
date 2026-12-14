import SwiftUI
#if os(macOS)
import VLCKit
#else
import TVVLCKit
#endif
import VideoToolbox
import CoreImage

/// Klatka z kanału do podglądu na liście Live TV – technologia „pierwsza klatka kluczowa”.
/// 1. Zapisana wcześniej klatka kanału pokazuje się natychmiast (pamięć + dysk), a w tle jest odświeżana.
/// 2. Aplikacja łączy się z kanałem i czyta transmisję tylko do pierwszej pełnej klatki kluczowej – wtedy od razu
///    zamyka połączenie (zwykle ułamek sekundy danych zamiast kilku megabajtów).
/// 3. Tę jedną klatkę dekoduje sprzętowo (VideoToolbox) i zmniejsza do 480×270.
/// 4. Gdy sprzętowe dekodowanie się nie uda (nietypowy strumień), klatkę wycina VLC z pobranego fragmentu.
/// Pobieranie jest przerywane w chwili włączenia kanału, więc nie zajmuje połączenia z dostawcą.
final class LiveThumbs: NSObject, ObservableObject, URLSessionDataDelegate, VLCMediaThumbnailerDelegate {
    static let shared = LiveThumbs()
    @Published private(set) var images: [Int: UIImage] = [:]
    @Published private(set) var loading: Int?
    private var stamps: [Int: Date] = [:]      // kiedy klatka była pobrana z kanału (nie z dysku)
    private var failed: [Int: Date] = [:]
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var current: Int?
    private var startedAt = Date()
    private var deadline: DispatchWorkItem?
    private var thumbnailer: VLCMediaThumbnailer?
    private var thumbFor: Int?
    private var queue: [Channel] = []
    private let work = DispatchQueue(label: "klatki", qos: .userInitiated)
    private static let ci = CIContext()
    private var file: URL { FileManager.default.temporaryDirectory.appendingPathComponent("klatka.ts") }
    private lazy var dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("klatki")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private func disk(_ id: Int) -> URL { dir.appendingPathComponent("\(Store.shared.currentId ?? "-")_\(id).jpg") }

    // stan czytania transmisji
    private var raw: [UInt8] = []
    private var pos = 0
    private var pmtPid = -1, videoPid = -1
    private var videoType: UInt8 = 0
    private var au: [UInt8] = []
    private var auStarted = false

    /// Fokus zatrzymał się na kanale. `more` – sąsiednie kanały do pobrania zawczasu.
    func request(_ ch: Channel, more: [Channel] = []) {
        guard PlayerModel.shared.kind == .none else { return }
        showDisk(ch.id)
        queue = ([ch] + more).filter { c in
            if let t = stamps[c.id], Date().timeIntervalSince(t) < 180 { return false }
            if let t = failed[c.id], Date().timeIntervalSince(t) < 300 { return false }
            return true
        }
        if thumbnailer != nil { return }   // VLC właśnie wycina klatkę z pliku – kolejka ruszy po nim
        if let c = current, c == queue.first?.id { queue.removeFirst(); return }   // ten kanał już się pobiera
        cancelDownload()
        next()
    }

    /// ostrzeżenie o pamięci: podglądy w pamięci wyrzucamy (zostają na dysku)
    func purge() { DispatchQueue.main.async { self.images.removeAll(); self.stamps.removeAll() } }

    /// Przerywa wszystko – wołane przed włączeniem kanału, żeby zwolnić połączenie z dostawcą.
    func cancel() { queue = []; cancelDownload(); loading = nil }

    private func showDisk(_ id: Int) {
        guard images[id] == nil else { return }
        let u = disk(id)
        work.async {
            guard let d = try? Data(contentsOf: u), let img = UIImage(data: d) else { return }
            DispatchQueue.main.async { if self.images[id] == nil { self.images[id] = img } }
        }
    }

    private func next() {
        guard current == nil, thumbnailer == nil, PlayerModel.shared.kind == .none, !queue.isEmpty, let p = Store.shared.profile else { return }
        // podglądy też jedno połączenie naraz: po zamkniętym przed chwilą (poprzedni podgląd) dajemy dostawcy chwilę
        let acct = Store.shared.currentId ?? "-"
        let since = ConnGate.shared.sinceClose(acct)
        if ConnGate.shared.limit(acct) <= 1 && since < 0.8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + (0.8 - since)) { [weak self] in self?.next() }
            return
        }
        let ch = queue.removeFirst()
        current = ch.id; loading = ch.id; startedAt = Date()
        raw = []; raw.reserveCapacity(1_500_000); pos = 0; pmtPid = -1; videoPid = -1; videoType = 0; au = []; auStarted = false
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        c.timeoutIntervalForRequest = 6
        let s = URLSession(configuration: c, delegate: self, delegateQueue: .main)
        session = s
        task = s.dataTask(with: Xtream(p: p).liveURL(ch.id))
        task?.resume()
        let w = DispatchWorkItem { [weak self] in self?.giveUp() }
        deadline = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: w)
    }

    private func cancelDownload() {
        if task != nil { ConnGate.shared.closed(Store.shared.currentId ?? "-") }
        deadline?.cancel(); deadline = nil
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
        current = nil; raw = []; au = []
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task else { return }
        raw.append(contentsOf: data)
        parse()
        if current != nil, raw.count >= 5_000_000 { giveUp() }
    }
    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard t === task else { return }
        giveUp()
    }

    // MARK: czytanie transmisji do pierwszej klatki kluczowej
    private func parse() {
        while current != nil, pos + 188 <= raw.count {
            if raw[pos] != 0x47 { pos += 1; continue }
            let b1 = raw[pos + 1], b3 = raw[pos + 3]
            let pusi = b1 & 0x40 != 0
            let pid = (Int(b1 & 0x1F) << 8) | Int(raw[pos + 2])
            let afc = (b3 >> 4) & 3
            var off = pos + 4
            if afc & 2 != 0 { off += 1 + Int(raw[pos + 4]) }
            let end = pos + 188
            pos = end
            guard afc & 1 != 0, off < end else { continue }
            if pid == 0 && pusi && pmtPid < 0 {
                let p = off + 1 + Int(raw[off])
                guard p + 12 <= end else { continue }
                let slen = (Int(raw[p + 1] & 0x0F) << 8) | Int(raw[p + 2])
                let send = min(end, p + 3 + slen - 4)
                var j = p + 8
                while j + 4 <= send {
                    if (Int(raw[j]) << 8) | Int(raw[j + 1]) != 0 { pmtPid = (Int(raw[j + 2] & 0x1F) << 8) | Int(raw[j + 3]); break }
                    j += 4
                }
            } else if pid == pmtPid && pusi && videoPid < 0 {
                let p = off + 1 + Int(raw[off])
                guard p + 12 <= end else { continue }
                let slen = (Int(raw[p + 1] & 0x0F) << 8) | Int(raw[p + 2])
                let send = min(end, p + 3 + slen - 4)
                var j = p + 12 + ((Int(raw[p + 10] & 0x0F) << 8) | Int(raw[p + 11]))
                while j + 5 <= send {
                    let st = raw[j]
                    if st == 0x1B || st == 0x24 { videoPid = (Int(raw[j + 1] & 0x1F) << 8) | Int(raw[j + 2]); videoType = st; break }
                    j += 5 + ((Int(raw[j + 3] & 0x0F) << 8) | Int(raw[j + 4]))
                }
            } else if pid == videoPid {
                if pusi {
                    if auStarted, !au.isEmpty, finishFrame() { return }
                    au.removeAll(keepingCapacity: true)
                    if off + 9 <= end, raw[off] == 0, raw[off + 1] == 0, raw[off + 2] == 1 { off += 9 + Int(raw[off + 8]) }
                    auStarted = true
                }
                if auStarted, off < end { au.append(contentsOf: raw[off..<end]) }
            }
        }
    }

    static func splitNals(_ b: [UInt8]) -> [[UInt8]] {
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

    /// Zebrana klatka: jeśli kluczowa – zamyka połączenie i dekoduje. Zwraca true, gdy pobieranie zakończono.
    private func finishFrame() -> Bool {
        guard au.count > 2000 else { return false }
        // szybkie odrzucenie zwykłych klatek: klatka kluczowa niesie zestaw parametrów (SPS) na początku
        let nals = LiveThumbs.splitNals(au)
        let hevc = videoType == 0x24
        var hasSPS = false, hasPPS = false, hasVPS = false, key = false
        for n in nals {
            guard let h = n.first else { continue }
            if hevc {
                let t = (h >> 1) & 0x3F
                if t == 32 { hasVPS = true } else if t == 33 { hasSPS = true } else if t == 34 { hasPPS = true } else if (16...21).contains(t) { key = true }
            } else {
                let t = h & 0x1F
                if t == 7 { hasSPS = true } else if t == 8 { hasPPS = true } else if t == 5 { key = true }
                else if t == 1, !key, n.count > 2, LiveThumbs.isISlice(n) { key = true }   // strumienie bez IDR: zwykła klatka typu I
            }
        }
        guard key, hasSPS, hasPPS, !hevc || hasVPS, let id = current else { return false }
        let took = Date().timeIntervalSince(startedAt)
        let keep = raw
        cancelDownload()   // połączenie z dostawcą jest już wolne
        work.async {
            let img = LiveThumbs.decode(hevc: hevc, nals: nals)
            DispatchQueue.main.async {
                if let cg = img { self.store(id, UIImage(cgImage: cg), took: took, how: "sprzętowo"); self.loading = nil; self.next() }
                else { self.vlcFallback(id, keep) }
            }
        }
        return true
    }

    /// slice_type z nagłówka plastra H.264 (2 i 7 = I)
    static func isISlice(_ n: [UInt8]) -> Bool {
        var bit = 8   // po bajcie nagłówka NAL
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

    /// `maxWidth` > 0: obraz w oryginalnych proporcjach, najwyżej tej szerokości (do odczytu zegara meczu), a w `original`
    /// rozdzielczość źródła. Domyślnie – miniatura 480×270.
    static func decode(hevc: Bool, nals: [[UInt8]], maxWidth: CGFloat = 0, original: UnsafeMutablePointer<CGSize>? = nil) -> CGImage? {
        func first(_ t: UInt8) -> [UInt8]? { nals.first { n in n.first.map { hevc ? ($0 >> 1) & 0x3F == t : $0 & 0x1F == t } ?? false } }
        let sets: [[UInt8]]
        if hevc { guard let v = first(32), let s = first(33), let p = first(34) else { return nil }; sets = [v, s, p] }
        else { guard let s = first(7), let p = first(8) else { return nil }; sets = [s, p] }
        var fmt: CMVideoFormatDescription?
        let ptrs = sets.map { s -> UnsafeMutablePointer<UInt8> in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); p.initialize(from: s, count: s.count); return p }
        defer { ptrs.forEach { $0.deallocate() } }
        let cptrs = ptrs.map { UnsafePointer<UInt8>($0) }
        let sizes = sets.map { $0.count }
        let st: OSStatus = hevc
            ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: cptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
            : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: cptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
        guard st == noErr, let f = fmt else { return nil }
        // plastry obrazu w formacie „długość + dane”
        var data = [UInt8]()
        for n in nals {
            guard let h = n.first else { continue }
            let vcl = hevc ? ((h >> 1) & 0x3F) <= 21 : (h & 0x1F == 1 || h & 0x1F == 5)
            guard vcl else { continue }
            let c = UInt32(n.count)
            data += [UInt8(c >> 24), UInt8((c >> 16) & 255), UInt8((c >> 8) & 255), UInt8(c & 255)]
            data += n
        }
        guard !data.isEmpty else { return nil }
        var bb: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb) == noErr, let block = bb else { return nil }
        guard data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }) == noErr else { return nil }
        var sb: CMSampleBuffer?
        var ssz = [data.count]
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: f, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &ssz, sampleBufferOut: &sb) == noErr, let sample = sb else { return nil }
        var sess: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: f, decoderSpecification: nil, imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &sess) == noErr, let s = sess else { return nil }
        defer { VTDecompressionSessionInvalidate(s) }
        var picture: CVImageBuffer?
        var info = VTDecodeInfoFlags()
        let ds = VTDecompressionSessionDecodeFrame(s, sampleBuffer: sample, flags: [], infoFlagsOut: &info) { status, _, img, _, _ in if status == noErr { picture = img } }
        VTDecompressionSessionWaitForAsynchronousFrames(s)
        guard ds == noErr, let pb = picture else { return nil }
        let w = CGFloat(CVPixelBufferGetWidth(pb)), h = CGFloat(CVPixelBufferGetHeight(pb))
        guard w > 16, h > 16 else { return nil }
        original?.pointee = CGSize(width: w, height: h)
        if maxWidth > 0 {
            let k = min(1, maxWidth / w)
            let big = CIImage(cvPixelBuffer: pb).transformed(by: CGAffineTransform(scaleX: k, y: k))
            return ci.createCGImage(big, from: CGRect(x: 0, y: 0, width: (w * k).rounded(.down), height: (h * k).rounded(.down)))
        }
        let img = CIImage(cvPixelBuffer: pb).transformed(by: CGAffineTransform(scaleX: 480 / w, y: 270 / h))
        return ci.createCGImage(img, from: CGRect(x: 0, y: 0, width: 480, height: 270))
    }

    private func store(_ id: Int, _ img: UIImage, took: Double, how: String) {
        images[id] = img; stamps[id] = Date(); failed[id] = nil
        if images.count > 80, let old = images.keys.first(where: { stamps[$0] == nil }) ?? stamps.min(by: { $0.value < $1.value })?.key { images[old] = nil; stamps[old] = nil }
        dlog("podgląd", "klatka kanału \(id): \(String(format: "%.2f", took)) s do klatki kluczowej, dekodowanie \(how)")
        let u = disk(id)
        work.async { if let d = img.jpegData(compressionQuality: 0.6) { try? d.write(to: u, options: .atomic) } }
    }

    /// Limit czasu albo koniec danych bez klatki kluczowej.
    private func giveUp() {
        guard let id = current else { return }
        let keep = raw
        cancelDownload()
        vlcFallback(id, keep)
    }

    // MARK: zapasowo – klatka wycinana przez VLC z pobranego fragmentu
    private func vlcFallback(_ id: Int, _ data: [UInt8]) {
        guard data.count > 200_000, data.first == 0x47, (try? Data(data).write(to: file, options: .atomic)) != nil else {
            failed[id] = Date(); loading = nil; next(); return
        }
        let t = VLCMediaThumbnailer(media: VLCMedia(url: file), andDelegate: self)
        t.thumbnailWidth = 480; t.thumbnailHeight = 270
        t.snapshotPosition = 0.3
        thumbnailer = t; thumbFor = id
        t.fetchThumbnail()
    }
    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        let img = UIImage(cgImage: thumbnail)
        DispatchQueue.main.async {
            if let id = self.thumbFor { self.store(id, img, took: 0, how: "VLC (zapasowo)") }
            self.vlcDone()
        }
    }
    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        DispatchQueue.main.async {
            if let id = self.thumbFor { self.failed[id] = Date(); dlog("podgląd", "nie udało się wyciąć klatki z kanału \(id)") }
            self.vlcDone()
        }
    }
    private func vlcDone() {
        thumbnailer = nil; thumbFor = nil; loading = nil
        try? FileManager.default.removeItem(at: file)
        next()
    }
}
