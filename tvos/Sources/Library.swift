import Foundation

/// Listy kategorii, kanałów, filmów i seriali bieżącego konta.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()
    @Published var liveCats: [Category] = []
    @Published var channels: [Channel] = []
    @Published var liveCounts: [String: Int] = [:]
    @Published var vodCats: [Category] = []
    @Published var movies: [Movie] = []
    @Published var seriesCats: [Category] = []
    @Published var series: [Series] = []
    @Published var loading = false
    @Published var error: String?
    @Published var accountInfo = ""
    private var loadedFor: String?

    func load(force: Bool = false) async {
        guard let p = Store.shared.profile else { return }
        if !force && loadedFor == p.id && !channels.isEmpty { return }
        loading = true; error = nil
        let api = Xtream(p: p)
        dlog("biblioteka", "wczytuję listy konta „\(p.name)”")
        do {
            let ui = try await api.login()
            if let exp = ui["exp_date"] as? String, let t = Double(exp) {
                let d = DateFormatter(); d.dateFormat = "dd.MM.yyyy"
                accountInfo = "Konto ważne do \(d.string(from: Date(timeIntervalSince1970: t)))"
            } else { accountInfo = "" }
            async let lc = api.categories("live")
            async let ch = api.liveStreams()
            async let vc = api.categories("vod")
            async let mv = api.movies()
            async let sc = api.categories("series")
            async let se = api.series()
            let (a, b) = try await (lc, ch)
            liveCats = a; channels = b
            PlayerModel.shared.allChannels = b
            var cnt: [String: Int] = [:]
            for c in b { cnt[c.catId, default: 0] += 1 }
            liveCounts = cnt
            loadedFor = p.id
            loading = false
            dlog("biblioteka", "kanały: \(b.count) w \(a.count) kategoriach")
            vodCats = (try? await vc) ?? []
            movies = (try? await mv) ?? []
            seriesCats = (try? await sc) ?? []
            series = (try? await se) ?? []
            dlog("biblioteka", "filmy: \(movies.count), seriale: \(series.count)")
        } catch {
            loading = false
            self.error = error.localizedDescription
            dlog("biblioteka", "błąd: \(error.localizedDescription)")
        }
    }

    func reset() { loadedFor = nil; liveCats = []; channels = []; vodCats = []; movies = []; seriesCats = []; series = [] }
}

/// Sprawdzanie nowej wersji (plik latest.json w publicznym repozytorium).
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var latest: String?
    @Published var notes: [String] = []
    @Published var status = ""
    static let url = URL(string: "https://raw.githubusercontent.com/kowalioza/wujatv/main/tvos-dist/latest.json")!

    var newer: Bool { latest.map { Updater.isNewer($0, appVersion) } ?? false }

    static func isNewer(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func check() async {
        status = "Sprawdzam…"
        do {
            var r = URLRequest(url: Updater.url); r.cachePolicy = .reloadIgnoringLocalCacheData; r.timeoutInterval = 15
            let (d, _) = try await URLSession.shared.data(for: r)
            guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let v = o["version"] as? String else { status = "Nieprawidłowa odpowiedź"; return }
            latest = v; notes = o["notes"] as? [String] ?? []
            status = newer ? "Dostępna nowa wersja \(v) – zainstaluj ją przez ATVLoadly" : "Masz najnowszą wersję (\(appVersion))"
            dlog("aktualizacje", "najnowsza wersja: \(v), zainstalowana: \(appVersion)")
        } catch {
            status = "Nie udało się sprawdzić: \(error.localizedDescription)"
        }
    }
}
