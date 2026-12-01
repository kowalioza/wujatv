import SwiftUI
import TVVLCKit

/// Klatka z kanału do podglądu na liście Live TV.
/// Aplikacja pobiera krótki fragment transmisji (połączenie da się przerwać w każdej chwili, więc nie blokuje
/// włączenia kanału), zapisuje go do pliku i dopiero z pliku wycina jedną klatkę.
final class LiveThumbs: NSObject, ObservableObject, URLSessionDataDelegate, VLCMediaThumbnailerDelegate {
    static let shared = LiveThumbs()
    @Published private(set) var images: [Int: UIImage] = [:]
    @Published private(set) var loading: Int?
    private var stamps: [Int: Date] = [:]
    private var failed: [Int: Date] = [:]
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buf = Data()
    private var current: Int?
    private var deadline: DispatchWorkItem?
    private var thumbnailer: VLCMediaThumbnailer?
    private var thumbFor: Int?
    private var pending: Channel?
    private let maxBytes = 4_000_000
    private var file: URL { FileManager.default.temporaryDirectory.appendingPathComponent("klatka.ts") }

    /// Wywoływane, gdy fokus zatrzyma się na kanale. Nic nie robi, gdy coś jest odtwarzane (jedno połączenie z dostawcą).
    func request(_ ch: Channel) {
        guard PlayerModel.shared.kind == .none, let p = Store.shared.profile else { return }
        if let t = stamps[ch.id], Date().timeIntervalSince(t) < 600 { return }
        if let t = failed[ch.id], Date().timeIntervalSince(t) < 300 { return }
        if thumbnailer != nil { pending = ch; return }   // klatka z pliku właśnie się wycina – kolejny kanał po niej
        cancelDownload()
        current = ch.id; loading = ch.id; buf = Data()
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": playerUserAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        c.timeoutIntervalForRequest = 8
        let s = URLSession(configuration: c, delegate: self, delegateQueue: .main)
        session = s
        task = s.dataTask(with: Xtream(p: p).liveURL(ch.id))
        task?.resume()
        let w = DispatchWorkItem { [weak self] in self?.finishDownload() }
        deadline = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }

    /// Przerywa pobieranie – wołane przed włączeniem kanału, żeby zwolnić połączenie z dostawcą.
    func cancel() { pending = nil; cancelDownload(); loading = nil }

    private func cancelDownload() {
        deadline?.cancel(); deadline = nil
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
        current = nil; buf = Data()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task else { return }
        buf.append(data)
        if buf.count >= maxBytes { finishDownload() }
    }
    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard t === task else { return }
        finishDownload()
    }

    private func finishDownload() {
        guard let id = current else { return }
        let data = buf
        cancelDownload()
        // za mało danych albo to nie jest transmisja (plansza, błąd dostawcy)
        guard data.count > 400_000, data.first == 0x47 else { failed[id] = Date(); loading = nil; next(); return }
        do { try data.write(to: file, options: .atomic) } catch { failed[id] = Date(); loading = nil; next(); return }
        let t = VLCMediaThumbnailer(media: VLCMedia(url: file), andDelegate: self)
        t.thumbnailWidth = 960; t.thumbnailHeight = 540
        t.snapshotPosition = 0.5
        thumbnailer = t; thumbFor = id
        t.fetchThumbnail()
    }

    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        let img = UIImage(cgImage: thumbnail)
        DispatchQueue.main.async {
            if let id = self.thumbFor {
                self.images[id] = img; self.stamps[id] = Date()
                if self.images.count > 60, let old = self.stamps.min(by: { $0.value < $1.value })?.key { self.images[old] = nil; self.stamps[old] = nil }
            }
            self.done()
        }
    }
    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        DispatchQueue.main.async {
            if let id = self.thumbFor { self.failed[id] = Date(); dlog("podgląd", "nie udało się wyciąć klatki z kanału \(id)") }
            self.done()
        }
    }
    private func done() {
        thumbnailer = nil; thumbFor = nil; loading = nil
        try? FileManager.default.removeItem(at: file)
        next()
    }
    private func next() { if let n = pending { pending = nil; request(n) } }
}
