import TVServices
import Foundation

/// Górna półka na ekranie głównym Apple TV: „Oglądaj dalej” (filmy i odcinki) oraz ostatnio oglądane kanały.
/// Dane podaje aplikacja przez swój lokalny serwer (tylko z tego samego urządzenia); rozszerzenie zapamiętuje
/// ostatnią odpowiedź, więc półka działa także wtedy, gdy aplikacja nie jest uruchomiona.
final class ContentProvider: TVTopShelfContentProvider {
    private struct Shelf: Decodable {
        struct V: Decodable { let key: String; let title: String; let image: String?; let progress: Double? }
        struct L: Decodable { let id: Int; let name: String; let image: String? }
        let wuja: Bool
        let vod: [V]
        let live: [L]
    }

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = Self.fetch()
            if let f = fresh { UserDefaults.standard.set(f, forKey: "polka") }
            guard let d = fresh ?? UserDefaults.standard.data(forKey: "polka"), let s = try? JSONDecoder().decode(Shelf.self, from: d), s.wuja,
                  !(s.vod.isEmpty && s.live.isEmpty) else {
                // Brak danych (aplikacja jeszcze nic nie przekazała): pozycja zastępcza – widać, że półka działa.
                let i = TVTopShelfSectionedItem(identifier: "start")
                i.title = "Otwórz WUJA TV – tu pojawią się ostatnio oglądane"
                i.imageShape = .hdtv
                if let u = URL(string: "wujatv://start") { i.playAction = TVTopShelfAction(url: u); i.displayAction = TVTopShelfAction(url: u) }
                let c = TVTopShelfItemCollection(items: [i]); c.title = "WUJA TV"
                completionHandler(TVTopShelfSectionedContent(sections: [c])); return
            }
            let images = Self.cacheImages((s.vod.compactMap { $0.image } + s.live.compactMap { $0.image }))
            var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
            let vod: [TVTopShelfSectionedItem] = s.vod.map { v in
                let i = TVTopShelfSectionedItem(identifier: v.key)
                i.title = v.title
                i.imageShape = .poster
                if let u = v.image.flatMap({ images[$0] }) { i.setImageURL(u, for: .screenScale1x); i.setImageURL(u, for: .screenScale2x) }
                if let p = v.progress, p > 0.01 { i.playbackProgress = min(p, 1) }
                if let u = URL(string: "wujatv://vod/\(v.key)") { i.playAction = TVTopShelfAction(url: u); i.displayAction = TVTopShelfAction(url: u) }
                return i
            }
            if !vod.isEmpty { let c = TVTopShelfItemCollection(items: vod); c.title = "Oglądaj dalej"; sections.append(c) }
            let live: [TVTopShelfSectionedItem] = s.live.map { l in
                let i = TVTopShelfSectionedItem(identifier: "ch\(l.id)")
                i.title = l.name
                i.imageShape = .square
                if let u = l.image.flatMap({ images[$0] }) { i.setImageURL(u, for: .screenScale1x); i.setImageURL(u, for: .screenScale2x) }
                if let u = URL(string: "wujatv://live/\(l.id)") { i.playAction = TVTopShelfAction(url: u); i.displayAction = TVTopShelfAction(url: u) }
                return i
            }
            if !live.isEmpty { let c = TVTopShelfItemCollection(items: live); c.title = "Ostatnio oglądane kanały"; sections.append(c) }
            completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
        }
    }

    private static func get(_ url: URL, timeout: Double) -> Data? {
        var r = URLRequest(url: url); r.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        URLSession.shared.dataTask(with: r) { d, resp, _ in
            if (resp as? HTTPURLResponse)?.statusCode == 200 { out = d }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.5)
        return out
    }

    /// Aplikacja nasłuchuje na porcie 8090 (albo kolejnym wolnym).
    private static func fetch() -> Data? {
        for port in 8090...8093 {
            if let u = URL(string: "http://127.0.0.1:\(port)/api/topshelf"), let d = get(u, timeout: 0.8), d.count > 10 { return d }
        }
        return nil
    }

    /// Obrazki (plakaty, loga kanałów) pobieramy do pamięci rozszerzenia i podajemy jako pliki – system nie musi wtedy
    /// sam łączyć się z serwerem dostawcy. Zwraca: adres z listy → adres do użycia.
    private static func cacheImages(_ urls: [String]) -> [String: URL] {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("polka", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var map: [String: URL] = [:]
        let lock = NSLock()
        let group = DispatchGroup()
        for s in Set(urls) {
            guard let remote = URL(string: s) else { continue }
            var h: UInt64 = 1469598103934665603
            for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            let ext = remote.pathExtension.isEmpty || remote.pathExtension.count > 4 ? "jpg" : remote.pathExtension
            let file = dir.appendingPathComponent(String(h, radix: 16) + "." + ext)
            if FileManager.default.fileExists(atPath: file.path) { map[s] = file; continue }
            map[s] = remote
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                if let d = get(remote, timeout: 3), d.count > 200, d.count < 3_000_000, (try? d.write(to: file)) != nil {
                    lock.lock(); map[s] = file; lock.unlock()
                }
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 4)
        lock.lock(); defer { lock.unlock() }
        return map
    }
}
