import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
#if os(macOS)
import VLCKit
#else
import TVVLCKit
#endif
import AVFoundation
import AVKit
import CoreMedia

/// Widok obrazu systemowego odtwarzacza Apple.
#if os(macOS)
final class PlayerLayerView: UIView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#else
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#endif

/// Często zmieniające się wartości odtwarzacza – osobno, żeby nie przerysowywać list przy każdej zmianie.
final class PlayerStats: ObservableObject {
    static let shared = PlayerStats()
    @Published var stalled = false
    @Published var videoSize = CGSize.zero
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var cushion: Double = 0
    @Published var fps = 0
    @Published var codec = ""
    /// realne dane strumienia z odtwarzacza, np. „1080p · 50 fps · H.264”
    var streamLabel: String {
        var p: [String] = []
        if videoSize.height > 0 { p.append(resLabel(videoSize)) }
        if fps > 0 { p.append("\(fps) kl/s") }
        if !codec.isEmpty { p.append(codec) }
        return p.joined(separator: " · ")
    }
}

/// Odtwarzacz: VLC czyta kanał z lokalnego bufora (Hub), a logika zapasu, zacięć, pamięci przerw dostawcy,
/// szybkiego ponownego łączenia i zapasowych źródeł działa jak w wersji Windows.
final class PlayerModel: NSObject, ObservableObject {
    static let shared = PlayerModel()
    let vlc = VLCMediaPlayer()

    enum Kind { case none, live, vod }
    @Published var kind: Kind = .none
    @Published var channel: Channel?
    @Published var list: [Channel] = []
    @Published var title = ""
    @Published var notice = ""
    @Published var epg: [EpgItem] = []
    /// Zapasowe źródło: ten sam kanał w innej jakości na tym koncie (profile == nil) albo na innym koncie.
    struct Alt: Identifiable { let ch: Channel; let profile: Profile?; var id: String { "\(profile?.id ?? ""):\(ch.id)" } }
    @Published var alts: [Alt] = []
    /// gdy gra źródło z innego konta: to konto i jego kanał (kanał na liście zostaje bez zmian)
    private var srcProfile: Profile?
    private var srcCh: Channel?
    private var liveApi: Xtream? { (srcProfile ?? Store.shared.profile).map { Xtream(p: $0) } }
    private func liveURL() -> URL? { guard let a = liveApi, let c = srcCh ?? channel else { return nil }; return a.liveURL(c.id) }
    @Published var paused = false
    private let stats = PlayerStats.shared
    private var stalled = false
    private var videoSize = CGSize.zero
    private var duration: Double = 0
    private var cushionNow: Double = 0
    /// prawdziwy zapas odtwarzacza Apple (z dat odcinków, HLS.realCushion); nil – nieznany
    private var realNow: Double?
    /// pełny ekran (inaczej obraz w podglądzie w Live TV)
    @Published var fullscreen = false
    private var lastState: VLCMediaPlayerState = .stopped
    private var pictureLogged = false
    private var openedAt = Date()

    var allChannels: [Channel] = []
    private var api: Xtream? { Store.shared.profile.map { Xtream(p: $0) } }
    private var source: LiveSource?
    private var gen = 0
    private var timer: Timer?
    private var lastT: Int32 = -1
    private var lastMove = Date()
    private var stallStart: Date?
    private var stalls: [(at: Date, dur: Double, prov: Bool, why: String)] = []
    private var sessionAt = Date()
    private var minuteAt = Date()
    private var vlcOpened = false
    private var firstDataAt: Date?
    private var noDataHandled = false
    private var audioBadHandled = false
    private var lastAltSwitch = Date.distantPast
    private var altTried: Set<String> = [] { didSet { for k in altTried.subtracting(oldValue) { altTriedAt[k] = Date() } } }
    /// kiedy dane źródło było wypróbowane – po 10 minutach znów może być zapasowym (raport 3.20.0: źródło wypróbowane
    /// na początku oglądania blokowało rezerwę do końca sesji, a dostawca w międzyczasie zwykle już działał)
    private var altTriedAt: [String: Date] = [:]
    private var curAltId: String { srcProfile.map { "\($0.id):\((srcCh ?? channel)?.id ?? -1)" } ?? ":\(channel?.id ?? -1)" }
    /// czy źródło może teraz być zapasowym: nie gra właśnie, nie było wypróbowane w ostatnich 10 min, nie zawiodło niedawno
    private func canTry(_ a: Alt) -> Bool {
        guard a.id != curAltId else { return false }
        if altTried.contains(a.id), let t = altTriedAt[a.id], Date().timeIntervalSince(t) < 600 { return false }
        return !PlayerModel.failedRecently("\(a.profile?.id ?? Store.shared.currentId ?? "-"):\(a.ch.id)")
    }
    private var standbyNoteAt = Date.distantPast
    private var rateNow: Float = 1
    private var vodKey: String?
    private var vodResume: Double = 0
    private var epgTask: Task<Void, Never>?
    private var noticeUntil = Date.distantPast
    private var directFallback = false

    // MARK: zapas
    private var mode: LatencyMode { Store.shared.settings.latency }
    private var provKey: String { srcProfile?.id ?? Store.shared.currentId ?? "-" }
    private var chKey: String { channel.map { "\(Store.shared.currentId ?? "-"):\($0.id)" } ?? "-" }

    /// Zapas docelowy (s): zapas trybu + pamięć przerw dostawcy na tym kanale (3 h) + wyuczony dodatek.
    var target: Double {
        // Zapas dodawany po przerwach u dostawcy ma górną granicę zależną od trybu – w „Minimalnym” najwyżej 8 s
        // (wcześniej potrafił urosnąć do 30 s, co kłóciło się z niskim opóźnieniem i psuło start w odtwarzaczu Apple).
        let cap: Double = mode == .low ? 14 : mode == .balanced ? 18 : 30
        var t = mode.base
        if let g = Store.shared.gapMem[chKey], Date().timeIntervalSince(g.at) < 3 * 3600 { t = max(t, min(g.s + 1.5, cap)) }
        else if let pg = (UserDefaults.standard.dictionary(forKey: "provGap") as? [String: Double])?[provKey], pg >= 1.5 {
            // kanał bez własnej historii: zapas na dwie typowe przerwy dostawcy (serwery nadające porcjami co ~2 s
            // przy zapasie na jedną porcję co chwilę dochodziły do zera – mikroprzycinki)
            t = max(t, min(pg * 2 + 1, cap))
        }
        // obraz HEVC / 4K (przez VLC, duża przepływność): mniejszy zapas kończył się zacięciami już przy zwykłym wahaniu dostawy
        if mode != .stable, HLS.shared.codecName == "HEVC" || videoSize.height >= 2000 { t = max(t, 8) }
        t = max(t, min(mode.base + (Store.shared.latExtra[chKey] ?? 0), cap))
        return t
    }
    private func gapRemember(_ s: Double) {
        guard s >= 1.5 else { return }
        var g = Store.shared.gapMem[chKey]
        if let old = g, Date().timeIntervalSince(old.at) < 3 * 3600 { g = GapMem(s: max(old.s, min(s, 30)), at: Date()) } else { g = GapMem(s: min(s, 30), at: Date()) }
        Store.shared.gapMem[chKey] = g
        if Store.shared.gapMem.count > 300 {
            Store.shared.gapMem.sorted { $0.value.at < $1.value.at }.prefix(100).forEach { Store.shared.gapMem.removeValue(forKey: $0.key) }
        }
    }

    /// Stały widok obrazu – VLC ma go od początku, zanim cokolwiek zostanie odtworzone.
    let videoView: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        v.backgroundColor = .black
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        return v
    }()
    private var directTried = false

    // systemowy odtwarzacz Apple (AVPlayer) – kanały na żywo przez lokalny HLS
    let av = AVPlayer()
    let avView: PlayerLayerView = {
        let v = PlayerLayerView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        v.backgroundColor = .black
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.isHidden = true
        return v
    }()
    private var useAV = false
    private var engineDecided = false
    private var avOpened = false
    private var avPlayed = false
    private var avWait: Date?
    private var avStatus = ""
    private var vlcOnly: Set<Int> = []
    /// Czas do pierwszych danych na tym koncie (średnia krocząca). Gdy kanał milczy wyraźnie dłużej niż zwykle, a jest
    /// zapasowe źródło – przełączamy szybciej niż po stałych 8 s (konto, które zwykle odpowiada w 0,5 s, po 4 s już nie odpowie).
    private var ttfb: [String: Double] = (UserDefaults.standard.dictionary(forKey: "ttfb") as? [String: Double]) ?? [:]
    private func ttfbNote(_ k: String, _ v: Double) {
        let x = min(max(v, 0.1), 12)
        ttfb[k] = ttfb[k].map { $0 * 0.7 + x * 0.3 } ?? x
        UserDefaults.standard.set(ttfb, forKey: "ttfb")
    }
    private var noDataLimit: Double {
        guard alts.contains(where: { canTry($0) }) else { return 8 }
        // czekanie na zwolnienie połączenia (konto z limitem 1) i jedna ponowna próba tego samego źródła (źródło ponawia,
        // gdy serwer nie odpowie w ok. 3 s – raport: pierwsze połączenie wisiało 8 s, drugie dało obraz po 0,7 s) – nie mniej niż 7 s
        return min(12, max(7, (ttfb[provKey] ?? 3) * 3))
    }
    /// kanały (konto:kanał) z rzadkimi klatkami kluczowymi – od razu przez VLC
    private var longGopChannels: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "longGopCh") ?? []) {
        didSet { UserDefaults.standard.set(Array(longGopChannels.suffix(400)), forKey: "longGopCh") }
    }
    private var longGopSwitched = false
    private var freezeCh: Int?
    private var freezeCount = 0
    private var picCount = 0
    private var picAt = Date()
    @Published var engineName = ""

    override init() {
        super.init()
        vlc.drawable = videoView
        avView.playerLayer.player = av
        avView.playerLayer.videoGravity = .resizeAspect
        av.automaticallyWaitsToMinimizeStalling = true
        // raport składany na głównym wątku (stan odtwarzacza zmienia się tylko tam); serwer czeka najwyżej 3 s
        NetWatch.shared.onChange = { [weak self] in self?.source?.networkChanged() }
        NetWatch.shared.start()
        LocalServer.shared.reportProvider = { [weak self] in
            let sem = DispatchSemaphore(value: 0)
            var out = ""
            DispatchQueue.main.async { out = self?.report() ?? ""; sem.signal() }
            if sem.wait(timeout: .now() + 3) == .timedOut { return "(aplikacja zajęta – sam dziennik)\n\n" + Log.shared.text() }
            return out
        }
    }

    func attach(_ container: UIView) {
        videoView.removeFromSuperview(); avView.removeFromSuperview()
        videoView.frame = container.bounds; avView.frame = container.bounds
        container.addSubview(videoView); container.addSubview(avView)
    }

    // MARK: TV na żywo
    /// klucz jakości konkretnego źródła (konto + kanał), żeby zacięcia źródła zapasowego nie obciążały głównego
    private var srcName: String { (srcCh ?? channel)?.name ?? "?" }
    private var srcAcct: String { (srcProfile ?? Store.shared.profile)?.name ?? "?" }
    private var qKey: String { "\(srcProfile?.id ?? Store.shared.currentId ?? "-"):\((srcCh ?? channel)?.id ?? -1)" }
    private var autoPicking = false
    /// Źródła, które przed chwilą nie odpowiedziały (przy włączaniu albo w porównaniu źródeł) – przez 15 minut idą na koniec
    /// kolejki zapasowych. Raport 3.15.1: pierwszym zapasem było źródło, które kwadrans wcześniej dwa razy nie dało obrazu.
    private static var recentFail: [String: Date] = [:]
    static func markFailed(_ key: String) { recentFail[key] = Date(); if recentFail.count > 200 { recentFail = recentFail.filter { Date().timeIntervalSince($0.value) < 900 } } }
    static func failedRecently(_ key: String) -> Bool { recentFail[key].map { Date().timeIntervalSince($0) < 900 } ?? false }
    private var swappedCh: Int?
    private var swappedAt = Date.distantPast
    private var flowAt = Date.distantPast
    private var flowHist: [Int] = []
    // zapas wraca w dół, gdy źródło znów nadąża; po obniżeniu jednorazowa korekta odległości od nadawania
    private var healthySince = Date()
    private var relaxAt = Date.distantPast
    private var trimAt: Date?
    private var trimReopenAt = Date.distantPast
    private var vlcBack = 0.0
    private var burstWaitLogged = false
    // krótkie przycięcia (0,6–1,5 s): za krótkie na „zacięcie”, ale widoczne na ekranie
    private var microN = 0, microSec = 0.0
    private var microFor = ""
    private func microStall(_ d: Double, _ now: Date) {
        guard kind == .live, !paused, pictureLogged, now.timeIntervalSince(openedAt) > 5 else { return }
        microN += 1; microSec += d
        let gap = source?.recentGap(within: d + 4) ?? 0
        dlog("odtwarzacz", "krótkie przycięcie \(d.s1) s (\(useAV ? "odtwarzacz Apple" : "VLC")) – " + (gap >= 1.2 ? "dostawca: przerwa w dostawie \(gap.s1) s" : "dane od dostawcy płynęły") + "; zapas \((realNow ?? cushionNow).s1) s")
        SourceStats.shared.micro(qKey, srcName, srcAcct)
    }
    /// Widz zaznacza chwilę przycięcia (opcje kanału) – w dzienniku zostaje znacznik ze stanem odtwarzacza.
    func markGlitch() {
        dlog("widz", "▶▶▶ ZAZNACZONE PRZYCIĘCIE OBRAZU (opcje kanału): „\(srcName)” · konto „\(srcAcct)”, \(engineName), zapas \((realNow ?? cushionNow).s1) s, przerwa w dostawie z ostatnich 10 s: \((source?.recentGap(within: 10) ?? 0).s1) s")
        flash("Zaznaczono w raporcie", 2)
    }
    // --- VLC na stabilnych źródłach (mniejsze opóźnienie) ---
    /// źródła, które co najmniej 10 minut grały z równym napływem i bez zacięć: klucz źródła → kiedy
    private var stableSrc: [String: Double] = (UserDefaults.standard.dictionary(forKey: "stableSrc") as? [String: Double]) ?? [:]
    /// źródła, na których VLC wybrany z tego powodu zaciął się z własnej winy – tam zostaje odtwarzacz Apple
    private var vlcBad: [String: Double] = (UserDefaults.standard.dictionary(forKey: "vlcBad") as? [String: Double]) ?? [:]
    private var vlcByStable = false
    static let stableVlcEnabled = false
    /// od kiedy w tej sesji nie było zacięcia (do oceny „źródło stabilne”)
    private var cleanSince = Date()
    private var stableLogged = false
    /// własny bufor VLC w sekundach (krótszy, gdy źródło jest stabilne)
    private var vlcCacheS: Double { vlcByStable ? 1.0 : 1.5 }
    private func vlcFailedHere(_ why: String) {
        guard vlcByStable else { return }
        vlcByStable = false
        vlcBad[qKey] = Date().timeIntervalSince1970; stableSrc[qKey] = nil
        if vlcBad.count > 300 { vlcBad = vlcBad.filter { Date().timeIntervalSince1970 - $0.value < 3 * 86400 } }
        UserDefaults.standard.set(vlcBad, forKey: "vlcBad"); UserDefaults.standard.set(stableSrc, forKey: "stableSrc")
        dlog("odtwarzacz", "VLC na tym źródle zawiódł (\(why)) – przez 3 dni to źródło gra przez odtwarzacz Apple")
    }
    // szybkie wznowienie po przerwie i sprawdzona rezerwa
    private var resumeAt = Date.distantPast
    private var realAtWait = 0.0
    private var altCheck: AltCheck?
    private var altCheckAt = Date.distantPast
    private var altVerified: Alt?

    private var altCheckAcct = ""
    private func cancelAltCheck() {
        if altCheck != nil { ConnGate.shared.closed(altCheckAcct) }
        altCheck?.cancel(); altCheck = nil; altVerified = nil
    }

    /// Sprawdzona rezerwa: gdy obraz stoi, bo źródło przestało wysyłać, łączymy się na chwilę z zapasem z innego konta.
    /// Jeśli zapas daje obraz, a główne źródło nadal milczy – przełączamy po ok. 5 s stania (zamiast po 15 s i na ślepo).
    private func standbyTick(_ now: Date) -> Bool {
        guard kind == .live, Store.shared.settings.autoAlt, !timeshift, !paused, !directFallback, let s = stallStart else {
            if altCheck != nil || altVerified != nil { cancelAltCheck() }
            return false
        }
        let stalled = now.timeIntervalSince(s)
        let silent = (source?.recentGap(within: 3) ?? 0) >= 1.5
        if altCheck == nil, altVerified == nil, stalled >= 3, silent, now.timeIntervalSince(lastAltSwitch) > 30, now.timeIntervalSince(altCheckAt) > 7 {
            let cur = Store.shared.currentId ?? "-"
            let playing = (srcProfile ?? Store.shared.profile)?.id ?? "-"
            // gdy gra źródło z innego konta, kanał z własnego konta też jest zapasowym (np. tam dostawca już działa)
            let pool = alts + (srcProfile != nil ? channel.map { [Alt(ch: $0, profile: nil)] } ?? [] : [])
            if let a = pool.first(where: { canTry($0) && ($0.profile?.id ?? cur) != playing }),
               let p = a.profile ?? Store.shared.profile {
                altCheckAt = now
                let key = "\(p.id):\(a.ch.id)"
                dlog("odtwarzacz", "obraz stoi \(stalled.s1) s, źródło milczy – sprawdzam zapasowe „\(a.ch.name)” (konto „\(p.name)”)")
                let chk = AltCheck()
                altCheck = chk; altCheckAcct = p.id
                chk.start(Xtream(p: p).liveURL(a.ch.id)) { [weak self] ok in
                    ConnGate.shared.closed(p.id)
                    guard let self = self, self.altCheck === chk else { return }
                    self.altCheck = nil
                    if ok { self.altVerified = a; dlog("odtwarzacz", "zapasowe „\(a.ch.name)” daje obraz") }
                    else { PlayerModel.markFailed(key); dlog("odtwarzacz", "zapasowe „\(a.ch.name)” nie odpowiada – pomijam") }
                }
            } else if now.timeIntervalSince(standbyNoteAt) > 60 {
                standbyNoteAt = now
                let other = pool.filter { ($0.profile?.id ?? cur) != playing }
                dlog("odtwarzacz", "obraz stoi, źródło milczy – brak zapasowego źródła do sprawdzenia: zapasowych \(pool.count), z innego konta \(other.count), "
                     + "w tym wypróbowanych w ostatnich 10 min lub niedawno niedziałających \(other.filter { !canTry($0) }.count)")
            }
        }
        // Źródło milczy od 20 s i nie ma sprawdzonego zapasu: zamiast zamrożonej klatki plansza „Brak sygnału”
        // i ponawianie co 20 s od nowa (raport 3.22.0: po zaniku źródła obraz stał 2 min 44 s bez żadnej informacji).
        if stalled >= 20, noSignal == nil, altCheck == nil, altVerified == nil, (source?.recentGap(within: 20) ?? 0) >= 18 {
            dlog("odtwarzacz", "obraz stoi \(stalled.s1) s, źródło milczy i nie ma działającego zapasu")
            markDead("źródło przestało nadawać")
            return false
        }
        if let a = altVerified, stalled >= 5, silent, let ch = channel {
            altVerified = nil
            stalls.append((s, stalled, true, "źródło przestało wysyłać obraz"))
            altTried.insert(a.id); altTriedAt[a.id] = now; lastAltSwitch = now
            dlog("odtwarzacz", "automatycznie: sprawdzone zapasowe źródło „\(a.ch.name)”\(a.profile.map { " (konto „\($0.name)”)" } ?? "") po \(stalled.s1) s stania")
            flash("Źródło przestało wysyłać obraz – przełączam na sprawdzone zapasowe" + (a.profile.map { " z konta „\($0.name)”" } ?? ""))
            let l = list
            if a.profile == nil { playLive(a.ch, in: l) } else { playLive(ch, in: l, source: a) }
            return true
        }
        return false
    }
    private var vlcDeepenAt = Date.distantPast
    private var prevPct = 100
    private var stallsFor = ""
    var sessionStalls: Int { stalls.count }

    /// Źródło, które ostatnio działało wyraźnie lepiej niż wybrany kanał (historia zacięć z 3 dni).
    private var betterWhy = ""
    private func betterSource(for ch: Channel) -> Alt? {
        let st = Store.shared, cur = st.currentId ?? "-"
        let cands = MainActor.assumeIsolated {
            Library.shared.siblings(of: ch).map { Alt(ch: $0, profile: nil) } + Library.shared.foreignSiblings(of: ch).map { Alt(ch: $1, profile: $0) }
        }
        func key(_ a: Alt) -> String { "\(a.profile?.id ?? cur):\(a.ch.id)" }
        if st.qLevel("\(cur):\(ch.id)") == 3, let b = cands.first(where: { st.qLevel(key($0)) == 1 }) { betterWhy = "ostatnio często się zacinał"; return b }
        // Pomiary z ostatnich 7 dni: zaczynamy od innego wariantu tylko przy wyraźnej, zmierzonej różnicy –
        // oba źródła oglądane co najmniej 10 minut, wybrane wyraźnie dokuczliwe, a tamto co najmniej trzykrotnie spokojniejsze.
        let mineKey = "\(cur):\(ch.id)"
        if let me = SourceStats.shared.score(mineKey), me.min >= 10, me.bad >= 30 {
            var best: Alt? = nil
            var bestBad: Double = me.bad / 3
            for a in cands {
                let k = key(a)
                if PlayerModel.failedRecently(k) { continue }
                guard let sc = SourceStats.shared.score(k), sc.min >= 10, sc.bad <= bestBad else { continue }
                best = a; bestBad = sc.bad
            }
            if let g = best { betterWhy = "w ostatnich dniach grał wyraźnie gorzej niż to źródło"; return g }
        }
        // Płynniejszy ruch: wybrane źródło ma 25/30 klatek, a inny wariant 50/60 i z pomiarów gra nie gorzej
        if let f = srcFps[mineKey], f > 0, f < 48 {
            let meBad: Double = SourceStats.shared.score(mineKey)?.bad ?? 0
            for a in cands {
                let k = key(a)
                let fps: Int = srcFps[k] ?? 0
                if fps < 48 || PlayerModel.failedRecently(k) { continue }
                guard let sc = SourceStats.shared.score(k), sc.min >= 10, sc.bad <= meBad + 5 else { continue }
                betterWhy = "ma mniej klatek na sekundę niż to źródło, które gra równie stabilnie"
                return a
            }
        }
        return nil
    }

    func playLive(_ ch: Channel, in list: [Channel], source alt0: Alt? = nil) {
        guard api != nil else { return }
        var alt = alt0
        // Wybór widza ma pierwszeństwo: gdy ten sam kanał zostanie wybrany ponownie w ciągu 2 minut od zastąpienia go
        // innym źródłem, włączamy dokładnie ten kanał (inaczej „zacinającego się” kanału nie dało się w ogóle włączyć).
        let insist = swappedCh == ch.id && Date().timeIntervalSince(swappedAt) < 120
        if insist { dlog("odtwarzacz", "„\(ch.name)” wybrany ponownie – włączam ten kanał mimo historii zacięć"); swappedCh = nil }
        if alt == nil, !autoPicking, !deadRetry, !insist, Store.shared.settings.autoAlt, let b = betterSource(for: ch) {
            swappedCh = ch.id; swappedAt = Date()
            dlog("odtwarzacz", "„\(ch.name)” \(betterWhy) – zaczynam od: „\(b.ch.name)”\(b.profile.map { " (konto „\($0.name)”)" } ?? "")")
            flash("Włączam źródło tego kanału, które gra lepiej. Wybierz kanał ponownie, aby włączyć dokładnie ten.", 7)
            if b.profile == nil { autoPicking = true; playLive(b.ch, in: list); autoPicking = false; return }
            alt = b
        }
        zapWork?.cancel(); zapWork = nil; zapPreview = nil
        LiveThumbs.shared.cancel()   // podgląd klatki nie może zajmować połączenia z dostawcą
        MainActor.assumeIsolated { SourceProbe.shared.cancel() }   // porównywanie źródeł też
        srcProfile = alt?.profile; srcCh = alt?.profile != nil ? alt?.ch : nil
        stopAll(keepKind: true)
        LocalServer.shared.ensureAlive()   // odtwarzacz pobiera obraz z lokalnego serwera – najpierw pewność, że odpowiada
        avReopens = 0; avBlackAt = nil
        starting = true; startLogged = false; engineAt = nil; epgLoaded = false; zapEpg = nil; timeshift = false; vlcCatchAt = nil
        if !deadRetry { noSignal = nil; deadTries = 0 }
        kind = .live; channel = ch; self.list = list; title = ch.name; fullscreen = true   // kanał zawsze gra na pełnym ekranie
        if list.contains(ch) { listAnchor = ch }
        // kanał z innego konta wybrany wprost (np. w Wydarzeniach): numer kanału należy do tamtego konta, więc zapasowe
        // źródła szukamy po nazwie, a nie po numerze (numery u różnych dostawców się powtarzają)
        let foreignOrigin = alt?.profile != nil && alt?.ch == ch
        epgProfile = foreignOrigin ? alt?.profile : nil
        alts = MainActor.assumeIsolated {
            foreignOrigin
                ? Library.shared.siblings(named: ch.name, from: alt?.profile?.id ?? "", id: ch.id).map { Alt(ch: $0.1, profile: $0.0) }
                : Library.shared.siblings(of: ch).map { Alt(ch: $0, profile: nil) } + Library.shared.foreignSiblings(of: ch).map { Alt(ch: $1, profile: $0) }
        }
        // Zapasowe źródła od najlepszego: najpierw te, które ostatnio grały bez zacięć, potem nieznane, na końcu zacinające się;
        // przy równej historii – źródło z płynniejszym ruchem (50 kl/s), potem wyższa jakość z nazwy.
        do {
            let cur = Store.shared.currentId ?? "-"
            func rank(_ a: Alt) -> (Int, Int, Int) {
                let k = "\(a.profile?.id ?? cur):\(a.ch.id)"
                let q = Store.shared.qLevel(k)
                if PlayerModel.failedRecently(k) { return (9, 0, 0) }
                return (q == 1 ? 0 : q == 0 ? 1 : q, (srcFps[k] ?? 0) >= 48 ? 0 : 1, -EventRules.quality(a.ch.name))
            }
            var ranked: [(i: Int, a: Alt, r: (Int, Int, Int))] = []
            for (i, a) in alts.enumerated() { ranked.append((i: i, a: a, r: rank(a))) }
            ranked.sort { (x, y) -> Bool in
                if x.r != y.r { return x.r < y.r }
                return x.i < y.i
            }
            alts = ranked.map { $0.a }
        }
        if altTried.isEmpty || !(altTried.contains(":\(ch.id)") || srcProfile != nil) { altTried = [":\(ch.id)"] }
        if let s = alt { altTried.insert(s.id) }
        if !foreignOrigin {
            Store.shared.lastChannel[Store.shared.currentId ?? "-"] = ch.id
            Store.shared.touchChannel(ch.id)
        }
        // historia zacięć zostaje, gdy to samo źródło jest tylko uruchamiane od nowa (strażnik, powrót do nadawania) –
        // inaczej kolejne zacięcia nigdy nie sumowały się do progu przejścia na zapasowe źródło
        if qKey != stallsFor { stalls = []; stallsFor = qKey }
        if qKey != microFor { microN = 0; microSec = 0; microFor = qKey }
        flowAt = .distantPast; flowHist = []; healthySince = Date(); trimAt = nil; burstWaitLogged = false; prevPct = 100
        vlcByStable = false; stableLogged = false; cleanSince = Date()
        sessionAt = Date(); minuteAt = Date(); stallStart = nil; setStalled(false); epg = []; memBase = 0
        videoSize = .zero; stats.videoSize = .zero; stats.fps = 0; stats.codec = ""
        vlcOpened = false; firstDataAt = nil; directFallback = false; directTried = false; rateNow = 1; noDataHandled = false; audioBadHandled = false
        gen = Hub.shared.reset()
        HLS.shared.reset(gen: gen)
        engineDecided = false; useAV = false; avOpened = false; engineName = ""; longGopSwitched = false
        guard let url = liveURL() else { return }
        if let p = srcProfile, let c = srcCh { title = "\(ch.name) · konto „\(p.name)”"; dlog("odtwarzacz", "źródło z konta „\(p.name)”: „\(c.name)”") }
        let src = LiveSource(url: url, name: (srcCh ?? ch).name, gen: gen)
        src.acct = (srcProfile ?? Store.shared.profile)?.id ?? "-"
        // typowa przerwa w dostawie u tego dostawcy – cisza krótsza od niej to norma, nie powód do ponownego łączenia
        src.typicalGap = (UserDefaults.standard.dictionary(forKey: "provGap") as? [String: Double])?[provKey] ?? 0
        // Dostawca uruchamiający kanał dopiero na żądanie odpowiada po 3–5 s (raport 3.11.1): ponowienie po 4,5 s przerywało
        // start tuż przed pierwszymi danymi i zaczynało go od nowa. Cierpliwość zależy od typowego czasu odpowiedzi konta.
        src.firstWait = min(7, max(3, (ttfb[provKey] ?? 1) * 2))
        if let g = Store.shared.gapMem[chKey], Date().timeIntervalSince(g.at) < 3 * 3600 { src.knownGap = g.s }
        if let api = liveApi {
            src.slotCheck = { (try? await api.login()).flatMap { Int("\($0["active_cons"] ?? "")") } }
        }
        src.onFatal = { [weak self] why in self?.sourceFailed(why) }
        src.onChunky = { [weak self] in self?.chunky(ch) }
        src.onFile = { [weak self] in
            guard let self = self, self.channel?.id == ch.id else { return }
            self.placeholder = true
            dlog("odtwarzacz", "dostawca wysłał plik zamiast transmisji (plansza zastępcza) – kanał jest u niego wyłączony")
            self.flash("Dostawca nadaje planszę zastępczą – ten kanał jest u niego teraz wyłączony", 12)
        }
        placeholder = false; vlcReopenAt = .distantPast
        source = src
        src.start()
        dlog("odtwarzacz", "kanał „\(ch.name)” – tryb: \(mode.rawValue), zapas docelowy \(target.s1) s")
        startTimer()
        loadEpg()
    }

    private func openVLC(back: Double) {
        let u = LocalServer.shared.liveURL(back: back, gen: gen)
        dlog("vlc", "otwieram \(u.absoluteString)")
        let m = VLCMedia(url: u)
        m.addOption(":network-caching=\(Int(vlcCacheS * 1000))")
        m.addOption(":clock-jitter=0")
        if Store.shared.settings.deinterlace {
            m.addOption(":deinterlace=-1")
            m.addOption(":deinterlace-mode=bob")
        } else {
            m.addOption(":deinterlace=0")
        }
        vlc.media = m
        vlc.play()
        vlcOpened = true; vlcLagExtra = 0; vlcBack = max(0, min(back, Hub.shared.bufferedSeconds))
        lastT = -1; lastMove = Date(); pictureLogged = false; openedAt = Date()
        avView.isHidden = true; videoView.isHidden = false; engineName = "VLC"
    }

    /// Zapas dla odtwarzacza Apple: w trybie „stabilnym” zostaje cały zapas od serwera (co najmniej 14 s).
    /// Kanały o długich odcinkach (rzadkie klatki kluczowe): odtwarzacz Apple nie pozwala podejść tak blisko nadawania –
    /// zostawiamy mu własną, bezpieczną odległość (3 odcinki) zamiast przechodzić na VLC.
    private var avSafe: Set<Int> = []
    private var avSafeNow: Bool { avSafe.contains(channel?.id ?? -1) }
    /// Docelowy PRAWDZIWY zapas odtwarzacza Apple: ile odebranego obrazu czeka za miejscem widocznym na ekranie
    /// (zapas trybu + odcinek w budowie). Raporty 3.7.2–3.7.7 pokazały, że odtwarzacz gra także z końcówki listy
    /// (przy 8,5 s prawdziwego zapasu obraz stanął dopiero po ok. 6,5 s bez danych), więc ta końcówka JEST zapasem –
    /// dokładanie do niej kolejnych sekund (3.7.6–3.8.1) tylko zwiększało opóźnienie.
    private var avGoal: Double { (mode == .stable ? max(target, 14) : target) + 1 }
    /// Odległość startu od końca listy: najmniejsza, na jaką pozwala odtwarzacz Apple (3 odcinki), chyba że tryb chce więcej.
    private var avTarget: Double {
        let td = Double(HLS.shared.targetDuration)
        let base = max(td * 3 + 0.5, avGoal - td / 2)
        return avSafeNow ? max(base, td * 4) : base
    }

    private func openAV() {
        // Znacznik startu w liście i odległość od nadawania zawsze razem (sam jeden z nich odtwarzacz Apple potrafi odrzucić).
        // W trybie bezpiecznym (po błędzie „too close to live”) odległość rośnie do 3 odcinków.
        HLS.shared.startOffset = avTarget
        HLS.shared.startMode = avMode
        HLS.shared.resetFloor()
        let item = AVPlayerItem(url: LocalServer.shared.hlsURL(gen: gen))
        if avMode != .head { item.configuredTimeOffsetFromLive = CMTime(seconds: avTarget, preferredTimescale: 600) }
        item.automaticallyPreservesTimeOffsetFromLive = false
        item.audioTimePitchAlgorithm = .timeDomain
        av.replaceCurrentItem(with: item)
        av.play()
        avOpened = true; avPlayed = false; avWait = nil; avStatus = ""; rateNow = 1; avErrSeen = 0; avCatchAt = nil; avSeeked = false; avDirect = false; cHist = []; rateAt = Date()
        openedAt = Date(); pictureLogged = false; avLogAt = Date()
        avView.isHidden = false; videoView.isHidden = true; engineName = "Apple"
    }

    /// Serwer wysyła porcję i zamyka połączenie. Najczęściej: konto jest w użyciu na innym urządzeniu (limit połączeń).
    /// Sprawdzamy to u dostawcy; jeśli limit nie jest przekroczony, kanał odtwarzamy z listy HLS dostawcy (.m3u8).
    private func chunky(_ ch: Channel) {
        guard kind == .live, channel?.id == ch.id, let api = liveApi else { return }
        source?.stop(); source = nil
        let g = gen
        Task { [weak self] in
            // nasze własne połączenie dostawca zwalnia z opóźnieniem – sprawdzamy kilka razy, zanim uznamy, że to inne urządzenie
            var act = -1, mx = -1
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let ui = try? await api.login()
                act = Int("\(ui?["active_cons"] ?? "")") ?? -1; mx = Int("\(ui?["max_connections"] ?? "")") ?? -1
                if mx <= 0 || act < mx { break }
            }
            await MainActor.run { [weak self] in
                guard let self = self, self.kind == .live, self.channel?.id == ch.id, self.gen == g else { return }
                dlog("odtwarzacz", "serwer zamyka połączenie zaraz po wysłaniu danych; konto: aktywne połączenia \(act), limit \(mx)")
                if mx > 0 && act >= mx {
                    self.flash("Dostawca zrywa połączenie: konto jest używane na innym urządzeniu (limit połączeń: \(mx)). Zamknij tam odtwarzanie.", 12)
                }
                // Najpierw zapasowe źródło z innego konta (raport 3.20.0: lista HLS dostawcy stanęła po 80 s z błędem HTTP 509
                // i obraz stał 23 minuty); listę HLS dostawcy bierzemy tylko wtedy, gdy zapasowego źródła nie ma.
                if Store.shared.settings.autoAlt, self.alts.contains(where: { self.canTry($0) }) {
                    self.switchAlt(auto: true, why: "Dostawca zrywa połączenie z tym źródłem")
                    return
                }
                self.openAVDirect(ch)
            }
        }
    }

    private var avDirect = false
    private var directStuckAt: Date?
    private func openAVDirect(_ ch: Channel) {
        guard let lu = liveURL() else { return }
        dropAV()
        directFallback = true; avDirect = true; directStuckAt = nil
        let u = URL(string: lu.absoluteString.replacingOccurrences(of: ".ts", with: ".m3u8"))!
        dlog("odtwarzacz", "odtwarzam listę HLS dostawcy (.m3u8) odtwarzaczem Apple")
        let asset = AVURLAsset(url: u, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": playerUserAgent]])
        let item = AVPlayerItem(asset: asset)
        av.replaceCurrentItem(with: item); av.play()
        useAV = true; avOpened = true; avPlayed = false; avWait = nil; avStatus = ""; rateNow = 1; avErrSeen = 0; avSeeked = true; cHist = []; rateAt = Date()
        openedAt = Date(); pictureLogged = false; avLogAt = Date()
        avView.isHidden = false; videoView.isHidden = true; engineName = "Apple (HLS dostawcy)"
    }
    private var avSeeked = false
    private var avReopens = 0
    private var avMode: HLS.StartMode = .normal
    private var avReopenAt = Date.distantPast
    private var avBlackAt: Date?
    private var avJumpAt = Date.distantPast
    /// zapas z ostatnich sekund – tempo zmieniamy według szczytu/dołka, nie według chwilowej wartości (ta skacze piłokształtnie)
    private var cHist: [(Date, Double)] = []
    private var rateAt = Date.distantPast

    /// Ponowne otwarcie odtwarzacza Apple na tym samym kanale (najwyżej 2 razy na kanał, nie częściej niż co 10 s).
    private func reopenAV(_ why: String) -> Bool {
        guard avReopens < 2, Date().timeIntervalSince(avReopenAt) > 10 else { return false }
        avReopens += 1; avReopenAt = Date()
        dlog("odtwarzacz", "odtwarzacz Apple: \(why) – ponowne otwarcie (\(avReopens)/2)")
        LocalServer.shared.ensureAlive()
        av.replaceCurrentItem(with: nil)
        if let s = stallStart { endStall(Date().timeIntervalSince(s)) }
        openAV()
        avCatchAt = Date().addingTimeInterval(5)   // 8 s po ponownym otwarciu: sprawdzenie, czy nie zostało dodatkowe opóźnienie
        return true
    }

    // MARK: tło / powrót aplikacji
    private var bgLive: (Channel, [Channel], Bool)?
    private var bgVod: (URL, String, String, String, (Int, Int)?)?
    private var bgVodSeries: (Series?, [Episode], String?) = (nil, [], nil)

    func appBackground() {
        bgLive = nil; bgVod = nil
        if kind == .live, let ch = channel { bgLive = (ch, list, fullscreen) }
        else if kind == .vod, let u = vodURL, let k = vodKey { bgVod = (u, vodTitle, k, vodName, vodSE); bgVodSeries = (vodSeries, vodEpisodes, vodImage) }
        if kind != .none {
            dlog("odtwarzacz", "aplikacja w tle – zatrzymuję odtwarzanie i zwalniam połączenie z dostawcą")
            stopAll(keepKind: false)
        }
    }

    func appForeground() {
        if let (ch, l, full) = bgLive {
            bgLive = nil
            dlog("odtwarzacz", "powrót do aplikacji – wznawiam kanał „\(ch.name)”")
            playLive(ch, in: l)
            fullscreen = full
        } else if let (u, t, k, n, se) = bgVod {
            bgVod = nil
            dlog("odtwarzacz", "powrót do aplikacji – wznawiam film/odcinek")
            playVOD(url: u, title: t, key: k, name: n, season: se?.0, episode: se?.1, image: bgVodSeries.2, series: bgVodSeries.0, episodes: bgVodSeries.1)
        }
    }
    private var placeholder = false
    private var vlcReopenAt = Date.distantPast
    private var rescueAt = Date.distantPast
    private var memBase = 0.0
    private var memCheckAt = Date.distantPast
    private var memRefreshAt = Date.distantPast

    /// Kontrola pamięci w trakcie oglądania – tylko zapis do dziennika, bez żadnej ingerencji w odtwarzanie.
    /// Po naprawie bufora wejściowego (3.6.4) pamięć przy oglądaniu jednego kanału powinna stać w miejscu;
    /// gdyby jednak rosła, dziennik pokaże o ile i w których buforach.
    private func memoryWatch(_ now: Date) {
        guard kind == .live, now.timeIntervalSince(memCheckAt) >= 30 else { return }
        memCheckAt = now
        let m = Diag.memory()
        if memBase == 0 || m.used < memBase { memBase = m.used }
        let grown = m.used - memBase
        if grown > 250, now.timeIntervalSince(memRefreshAt) > 600 {
            memRefreshAt = now
            dlog("pamięć", "UWAGA: od początku kanału pamięć wzrosła o \(Int(grown)) MB (zajęte \(Int(m.used)) MB, do limitu \(Int(m.left)) MB); bufory aplikacji: kanał \(Int(Hub.shared.heldMB)) MB, odcinki \(Int(HLS.shared.heldMB)) MB")
        }
    }
    private var avLogAt = Date()
    private var avErrSeen = 0
    /// konto, do którego należy grany kanał, gdy został wybrany wprost z innego konta (Wydarzenia) – do programu TV
    private var epgProfile: Profile?
    /// chwila końca zacięcia – zaraz po niej jednorazowy powrót bliżej nadawania
    private var avCatchAt: Date?

    private func dropAV() {
        if avOpened { av.pause(); av.replaceCurrentItem(with: nil) }
        avOpened = false; useAV = false; engineDecided = true
        avView.isHidden = true; videoView.isHidden = false; engineName = "VLC"
    }

    private func fallbackToVLC(_ why: String) {
        if avDirect { avDirect = false; directPlay("odtwarzacz Apple: \(why)"); return }
        dlog("odtwarzacz", "odtwarzacz Apple: \(why) – przełączam ten kanał na VLC")
        if let id = channel?.id { vlcOnly.insert(id) }
        av.pause(); av.replaceCurrentItem(with: nil)
        avOpened = false; useAV = false
        if let s = stallStart { stallStart = nil; setStalled(false); _ = s }
        openVLC(back: min(target, Hub.shared.bufferedSeconds))
    }

    private func tickAV(_ now: Date) {
        guard avOpened, let item = av.currentItem else { return }
        if item.status == .failed {
            let e = item.error.map { "\($0.localizedDescription)" } ?? "nieznany błąd"
            let extra = item.errorLog()?.events.last.map { " [\($0.errorStatusCode) \($0.errorComment ?? "")]" } ?? ""
            if extra.lowercased().contains("close to live"), !avDirect, let id = channel?.id, !avSafe.contains(id) {
                avSafe.insert(id)
                dlog("odtwarzacz", "odtwarzacz Apple: \(extra) – kanał ma długie odcinki (\(HLS.shared.targetDuration) s); otwieram ponownie z bezpieczną odległością od nadawania")
                av.replaceCurrentItem(with: nil)
                openAV(); return
            }
            fallbackToVLC("błąd: \(e)\(extra)"); return
        }
        let sz = item.presentationSize
        if sz != videoSize { videoSize = sz; stats.videoSize = sz }
        let tcs = av.timeControlStatus
        let name = tcs == .playing ? "odtwarzanie" : tcs == .paused ? "pauza" : "oczekiwanie na dane"
        if name != avStatus { avStatus = name; dlog("apple", "stan: \(name)") }
        let el = now.timeIntervalSince(openedAt)
        // Lista HLS dostawcy: tu nie działa nasz nadzór nad buforem – odtwarzacz Apple potrafił po błędzie serwera
        // przejść w pauzę i stać do końca oglądania, a w raporcie nie było ani jednego zacięcia (raport 3.20.0: 23 minuty).
        if avDirect, avPlayed, !paused, tcs != .playing {
            if directStuckAt == nil { directStuckAt = now; if stallStart == nil { stallStart = now; setStalled(true) } }
            if let t = directStuckAt, now.timeIntervalSince(t) > 8, let ch = channel {
                directStuckAt = nil
                dlog("odtwarzacz", "lista HLS dostawcy: odtwarzacz stoi \(now.timeIntervalSince(t).s1) s (stan: \(name)) – " + (alts.isEmpty ? "uruchamiam kanał od nowa" : "przechodzę na zapasowe źródło"))
                if let s = stallStart { endStall(now.timeIntervalSince(s)) }
                if Store.shared.settings.autoAlt, alts.contains(where: { canTry($0) }) { switchAlt(auto: true, why: "Źródło przestało działać"); return }
                playLive(ch, in: list)
                return
            }
        } else if avDirect, tcs == .playing { directStuckAt = nil }
        let noSeek = !avDirect && HLS.shared.noIDR == true
        if !pictureLogged && sz.width > 0 {
            pictureLogged = true
            startDone(now)
            dlog("apple", "obraz \(Int(sz.width))x\(Int(sz.height)) po \(el.s1) s" + (noSeek ? " (tryb startu „\(avMode.rawValue)”)" : ""))
            if noSeek { UserDefaults.standard.set(avMode.rawValue, forKey: "noIdrMode") }
        } else if !pictureLogged && noSeek && avMode == .head && el > 5 {
            // krótka lista od początku nie ruszyła – druga próba: cała lista od pierwszego odebranego odcinka (tak działały starsze wersje)
            dlog("odtwarzacz", "odtwarzacz Apple: tryb „head” bez obrazu po 5 s (stan: \(name)) – próbuję trybu „full”")
            avMode = .full
            av.replaceCurrentItem(with: nil)
            openAV(); return
        } else if !pictureLogged && el > (noSeek ? 9 : 15) && (avDirect || HLS.shared.count > 0) {
            fallbackToVLC("brak obrazu po \(noSeek ? 9 : 15) s (stan: \(name), odcinków: \(HLS.shared.count))"); return
        }
        var c = 0.0
        var edge = 0.0
        if let r = item.seekableTimeRanges.last?.timeRangeValue {
            edge = CMTimeGetSeconds(CMTimeRangeGetEnd(r))
            let t = CMTimeGetSeconds(item.currentTime())
            if edge.isFinite && t.isFinite { c = max(0, edge - t) }
        }
        cushionNow = c
        realNow = avDirect ? nil : item.currentDate().flatMap { HLS.shared.realCushion(playDate: $0, gen: gen) }
        // na pasku: prawdziwy zapas, gdy znany (zapas „wg odtwarzacza” nie obejmuje końcówki listy, którą odtwarzacz trzyma w rezerwie)
        let shown = realNow ?? c
        if abs(shown - stats.cushion) >= 0.5 { stats.cushion = shown }
        if tcs == .playing {
            if avPlayed, stallStart == nil, let w = avWait { let d = now.timeIntervalSince(w); if d >= 0.5 && d < 1.6 { microStall(d, now) } }
            avPlayed = true; avWait = nil
            if starting, el > 3 { starting = false }
            if let s = stallStart { endStall(now.timeIntervalSince(s)); avCatchAt = now }
        } else if tcs == .waitingToPlayAtSpecifiedRate && avPlayed && !paused {
            if avWait == nil { avWait = now; realAtWait = realNow ?? 0 }
            // Szybkie wznowienie: dostawca znów wysyła i zebrało się dość nowego obrazu, a odtwarzacz dalej czeka
            // (raport 3.12.3: stał 6 s, mając 11,8 s obrazu). Otwieramy go od razu, bez czekania na próg 6 s.
            if !avDirect, !placeholder, let w = avWait, now.timeIntervalSince(w) > 1.5, let real = realNow,
               real >= max(avTarget, realAtWait + 2), (source?.recentGap(within: 2) ?? 0) < 1.5,
               now.timeIntervalSince(openedAt) > 4, now.timeIntervalSince(resumeAt) > 8 {
                resumeAt = now
                dlog("odtwarzacz", "odtwarzacz Apple stoi \(now.timeIntervalSince(w).s1) s, a nowego obrazu jest już \(real.s1) s – otwieram od razu")
                LocalServer.shared.ensureAlive()
                av.replaceCurrentItem(with: nil)
                if let s = stallStart { endStall(now.timeIntervalSince(s)) }
                openAV()
                avCatchAt = Date().addingTimeInterval(5)
                return
            }
            if stallStart == nil, let w = avWait, now.timeIntervalSince(w) > 0.7 { stallStart = w }
            // Odtwarzacz stoi ponad 6 s, choć dane od dostawcy płyną – otwieramy go na nowo (zamiast czekać w nieskończoność).
            if !avDirect, !placeholder, let w = avWait, now.timeIntervalSince(w) > 6, (source?.recentGap(within: 6) ?? 0) < 1.5, now.timeIntervalSince(openedAt) > 8 {
                if reopenAV("odtwarzacz stał 6 s mimo napływu danych") { return }
            }
        }
        // Dźwięk gra, a obrazu nie ma (czarny ekran): warstwa obrazu nie jest gotowa mimo odtwarzania.
        if tcs == .playing, !avDirect, !placeholder, HLS.shared.codecName != "", el > 3 {
            if avView.playerLayer.isReadyForDisplay { avBlackAt = nil }
            else {
                if avBlackAt == nil { avBlackAt = now }
                if let b = avBlackAt, now.timeIntervalSince(b) > 3 {
                    avBlackAt = nil
                    if noSeek && avMode == .head { avMode = .full; dlog("odtwarzacz", "tryb „head”: dźwięk bez obrazu – przechodzę na tryb „full”") }
                    if reopenAV("dźwięk bez obrazu przez 3 s") { return }
                }
            }
        }
        // komunikaty odtwarzacza Apple o problemach z listą/odcinkami (np. lista bez zmian, za długi odcinek) – do dziennika
        if let evs = item.errorLog()?.events, evs.count > avErrSeen {
            for e in evs[avErrSeen...].prefix(3) {
                dlog("apple", "komunikat odtwarzacza: \(e.errorStatusCode) \(e.errorDomain) \(e.errorComment ?? "")")
            }
            avErrSeen = evs.count
        }
        if now.timeIntervalSince(avLogAt) >= 15 {
            avLogAt = now
            let ev = item.accessLog()?.events.last
            dlog("apple", "zapas \(c.s1) s (rzeczywisty \(realNow.map { "\($0.s1) s" } ?? "?")), tempo \(av.rate), zgubione klatki \(ev?.numberOfDroppedVideoFrames ?? -1), zacięcia wg odtwarzacza \(ev?.numberOfStalls ?? -1), bufor pełny: \(item.isPlaybackBufferFull), nadąża: \(item.isPlaybackLikelyToKeepUp)")
        }
        guard tcs == .playing, !paused, stallStart == nil, !avDirect, !placeholder, el > 1.5, edge.isFinite, edge > 0 else { return }
        if noSeek { return }   // strumień bez IDR: każdy przeskok i zmiana tempa kończyły się czarnym ekranem albo zniekształconym obrazem
        // Stałe tempo 1,0 – zawsze. Każda zmiana tempa (0,97 / 1,03) to nierówny rytm klatek przez całe minuty, co widz
        // odbierał jako drobne przycinanie obrazu przy równym dźwięku. Odległość od nadawania poprawiamy wyłącznie
        // pojedynczym przeskokiem w chwili, gdy obraz i tak rusza od nowa: zaraz po starcie kanału albo po zacięciu.
        if rateNow != 1 { rateNow = 1; av.rate = 1 }
        guard let real = realNow else { return }
        let td = Double(HLS.shared.targetDuration)
        // bliżej niż 3 odcinki listy + odcinek w budowie odtwarzacz Apple nie podejdzie
        let goal = max(avGoal, td * 3 + 1.5)
        let excess = real - goal
        func jump(_ why: String) -> Bool {
            let d = min(excess, c - 0.3)     // nie dalej niż koniec zakresu odtwarzacza
            guard d >= 1.5 else { return false }
            avJumpAt = now
            dlog("apple", "\(why): zapas \(real.s1) s, docelowy \(goal.s1) s – przeskok o \(d.s1) s bliżej nadawania")
            let tol = CMTime(seconds: 1.0, preferredTimescale: 600)
            av.seek(to: CMTime(seconds: edge - c + d, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
            return true
        }
        if !avSeeked && el > 2.5 {
            avSeeked = true
            if excess >= 3, jump("start") { return }
        }
        // Powrót bliżej nadawania 3 s po zacięciu (wtedy dostawca zdążył już dosłać zaległy obraz) albo po obniżeniu zapasu.
        // Najpierw przeskok; gdy odtwarzacz Apple na niego nie pozwala (raporty 3.12: nadmiar 5–10 s zostawał, bo przeskok
        // sięga tylko do końca zakresu odtwarzacza) – ponowne otwarcie przy docelowej odległości: mignięcie ok. 0,3 s,
        // nie częściej niż raz na 2 minuty.
        func closer(_ why: String, need: Double) -> Bool {
            guard mode != .stable, !timeshift, excess >= need else { return false }
            if jump(why) { return true }
            guard excess >= 4, now.timeIntervalSince(trimReopenAt) > 120 else { return false }
            trimReopenAt = now
            dlog("apple", "\(why): zapas \(real.s1) s, docelowy \(goal.s1) s – ponowne otwarcie bliżej nadawania")
            av.replaceCurrentItem(with: nil)
            openAV()
            return true
        }
        if let t = avCatchAt, now.timeIntervalSince(t) >= 3 {
            avCatchAt = nil
            if closer("po zacięciu", need: 2.5) { return }
        }
        if let t = trimAt, now.timeIntervalSince(t) >= 1 {
            trimAt = nil
            if closer("mniejszy zapas", need: 3) { return }
        }
        // rzadki przypadek: zapas urósł bez zacięcia (np. dostawca dosłał zaległy obraz) – jeden przeskok, nie częściej niż co 30 s
        if !timeshift, now.timeIntervalSince(avJumpAt) > 30 {
            if mode == .stable { if excess >= 20 { _ = jump("nadmiar zapasu") } }
            else if excess >= 8 { _ = closer("nadmiar zapasu", need: 8) }
        }
    }

    // MARK: liczba klatek i tryb ekranu
    /// Gdy ekran pracuje w 50 Hz, a kanał ma 30/60 klatek (kanały z USA: NBA, NHL) – albo odwrotnie – klatki nie dzielą się
    /// równo na odświeżenia i ruch „szarpie” mimo braku zacięć. Aplikacja prosi wtedy system o tryb ekranu zgodny z kanałem.
    /// Działa tylko przy włączonym w Apple TV: Ustawienia → Wideo i audio → Dopasuj zawartość → Dopasuj liczbę klatek.
    /// W 3.7.3 ta funkcja zamykała aplikację: biblioteka systemowa AVKit nie była dołączona, więc okno nie miało
    /// właściwości avDisplayManager. Teraz AVKit jest dołączana jawnie, a przed użyciem sprawdzamy, czy właściwość istnieje.
    private var dispRate: Float = 0
    private var dispNote = ""
    #if os(macOS)
    /// macOS: system sam dobiera odświeżanie ekranu – aplikacja niczego nie przełącza.
    private func matchDisplay(fps: Double, size: CGSize, hevc: Bool) {}
    private func resetDisplay() {}
    #else
    private static let avkitName = NSStringFromClass(AVPlayerViewController.self)   // wymusza dołączenie AVKit
    private var displayManager: AVDisplayManager? {
        _ = PlayerModel.avkitName
        guard let win = avView.window ?? videoView.window, win.responds(to: NSSelectorFromString("avDisplayManager")) else { return nil }
        return win.avDisplayManager
    }
    private func matchDisplay(fps: Double, size: CGSize, hevc: Bool) {
        // Prosimy tylko o „rodzinę” odświeżania: 50 Hz dla 25/50 klatek (Europa), 59,94 Hz dla 30/60 (USA), 23,976 dla filmu.
        // W 3.9.0 prośba szła osobno dla 25 i dla 50 klatek – ekran gasł przy zwykłej zmianie kanału. Teraz tryb zmienia się
        // najwyżej przy przejściu między kanałem europejskim a amerykańskim, i tylko po włączeniu tej opcji w Ustawieniach.
        guard fps > 20 else { return }
        let rate: Float = fps < 24.5 ? 23.976 : (abs(fps - 25) < 1.2 || abs(fps - 50) < 2.4) ? 50 : 59.94
        let hz = UIScreen.main.maximumFramesPerSecond
        let fits = hz > 0 && abs(Double(hz) - Double(rate)) < 1
        guard Store.shared.settings.matchRate, !placeholder else {
            note("obraz \(stats.fps) kl/s, ekran \(hz) Hz" + (fits ? " – pasują do siebie" : " – nie pasują (ruch może być nierówny; przełączanie ekranu jest wyłączone w Ustawieniach aplikacji)"))
            return
        }
        guard let dm = displayManager else { note("obraz \(stats.fps) kl/s, ekran \(hz) Hz – system nie udostępnia przełączania trybu ekranu"); return }
        guard dm.isDisplayCriteriaMatchingEnabled else {
            note("obraz \(stats.fps) kl/s, ekran \(hz) Hz" + (fits ? " – pasują do siebie" : " – nie pasują; w Apple TV wyłączone jest „Dopasuj liczbę klatek”"))
            return
        }
        if abs(rate - dispRate) < 0.01 || (dispRate == 0 && fits) { return }   // ekran już pracuje w zgodnym trybie – nic nie ruszamy
        var fd: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                       width: Int32(max(size.width, 16)), height: Int32(max(size.height, 16)), extensions: nil, formatDescriptionOut: &fd)
        guard let f = fd else { return }
        dm.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: rate, formatDescription: f)
        dispRate = rate
        note("obraz \(stats.fps) kl/s – poproszono system o tryb \(rate) Hz (ekran był \(hz) Hz)")
    }
    private func note(_ t: String) { if t != dispNote { dispNote = t; dlog("ekran", t) } }
    /// po wyjściu z odtwarzacza – ekran wraca do trybu systemowego
    private func resetDisplay() {
        guard dispRate > 0 else { return }
        dispRate = 0
        displayManager?.preferredDisplayCriteria = nil
    }
    #endif

    /// Liczba klatek zapamiętana dla źródła (konto:kanał) – do podpowiedzi o płynniejszym źródle.
    private var srcFps: [String: Int] = (UserDefaults.standard.dictionary(forKey: "srcFps") as? [String: Int]) ?? [:]
    private var fpsHinted: Set<String> = []
    /// „ruch na sekundę”: obraz z przeplotem pokazuje 50/60 półobrazów, progresywny – tyle, ile ma klatek
    private func fpsKnown(_ f: Double) {
        let r = [24, 25, 30, 50, 60].min { abs(Double($0) - f) < abs(Double($1) - f) } ?? Int(f.rounded())
        stats.fps = r
        let il = HLS.shared.isInterlaced == true
        let motion = il && r <= 30 ? r * 2 : r
        if srcFps[qKey] != motion {
            srcFps[qKey] = motion
            if srcFps.count > 800 { srcFps.removeAll(); srcFps[qKey] = motion }
            UserDefaults.standard.set(srcFps, forKey: "srcFps")
        }
        dlog("obraz", "liczba klatek: \(String(format: "%.2f", f))/s" + (il ? " (z przeplotem – ruch \(motion) razy na sekundę)" : " (progresywny)"))
        matchDisplay(fps: f, size: videoSize, hevc: HLS.shared.codecName == "HEVC")
        // Sport w 25 klatkach progresywnych wygląda mniej płynnie niż w 50 – to cecha źródła, nie zacięcie.
        // Jednorazowa podpowiedź (raz na kanał w danym uruchomieniu), gdy jest inne źródło tego kanału.
        if !il, r <= 30, !alts.isEmpty, !fpsHinted.contains(qKey) {
            fpsHinted.insert(qKey)
            let cur = Store.shared.currentId ?? "-"
            let better = alts.first { (srcFps["\($0.profile?.id ?? cur):\($0.ch.id)"] ?? 0) >= 50 }
            if let b = better {
                flash("To źródło nadaje \(r) klatek/s – ruch jest mniej płynny. „\(b.ch.name)” ma 50 klatek/s (▶ Opcje → Źródło)", 9)
            }
            dlog("obraz", "źródło \(r) kl/s progresywne – ruch mniej płynny niż przy 50 kl/s; inne źródła tego kanału: \(alts.count)" + (better.map { ", znane 50 kl/s: „\($0.ch.name)”" } ?? ""))
        }
    }

    // MARK: odtwarzacz wybrany dla kanału
    /// Wybór odtwarzacza dla konkretnego źródła (konto:kanał) z panelu opcji – ważniejszy niż ustawienie ogólne.
    private var engFor: [String: String] = (UserDefaults.standard.dictionary(forKey: "engFor") as? [String: String]) ?? [:]
    private var enginePref: String { engFor[qKey] ?? Store.shared.settings.engine ?? "auto" }
    var engineChoice: String { engFor[qKey] ?? "auto" }
    func cycleEngine() {
        guard kind == .live, let ch = channel else { return }
        let order = ["auto", "apple", "vlc"]
        let next = order[((order.firstIndex(of: engineChoice) ?? 0) + 1) % order.count]
        if next == "auto" { engFor.removeValue(forKey: qKey) } else { engFor[qKey] = next }
        if engFor.count > 400 { engFor.removeAll(); if next != "auto" { engFor[qKey] = next } }
        UserDefaults.standard.set(engFor, forKey: "engFor")
        dlog("odtwarzacz", "wybór odtwarzacza dla „\(ch.name)”: \(next)")
        if next != "auto" { longGopChannels.remove(qKey); vlcOnly.remove((srcCh ?? ch).id) }
        let alt: Alt? = srcProfile.flatMap { pr in srcCh.map { Alt(ch: $0, profile: pr) } }
        let keep = altTried
        playLive(ch, in: list, source: alt)
        altTried = keep
        objectWillChange.send()
    }

    /// ostatni kanał z bieżącej listy – miejsce na liście, gdy gra źródło zapasowe spoza niej
    private var listAnchor: Channel?
    /// pozycja oglądanego kanału na bieżącej liście
    var listIndex: Int? {
        if let z = zapPreview, let i = list.firstIndex(of: z) { return i }
        if let c = channel, let i = list.firstIndex(of: c) { return i }
        if let a = listAnchor, let i = list.firstIndex(of: a) { return i }
        return nil
    }

    /// okno z obrazem w przewodniku (nil = cały ekran)
    @Published var miniRect: CGRect?

    /// Powrót do poprzednio oglądanego kanału.
    func prevChannel() {
        let ids = Store.shared.recentCh[Store.shared.currentId ?? "-"] ?? []
        guard let id = ids.dropFirst().first, let ch = MainActor.assumeIsolated({ Library.shared.chById[id] }) else { flash("Brak poprzedniego kanału"); return }
        altTried = []
        playLive(ch, in: list.contains(ch) ? list : MainActor.assumeIsolated { Library.shared.chByCat[ch.catId] ?? [ch] })
    }

    /// kanał wybrany ▲▼, który włączy się, gdy pilot na chwilę się zatrzyma (pasek pokazuje go od razu)
    @Published var zapPreview: Channel?
    /// audycja „teraz” kanału wybranego ▲▼ (z pamięci listy kanałów)
    @Published var zapEpg: EpgItem?
    /// kanał się włącza: od wciśnięcia do pierwszego obrazu
    @Published var starting = false
    /// program bieżącego kanału został już pobrany (pusty = naprawdę brak informacji)
    @Published var epgLoaded = false
    /// kanał nie odpowiada i nie ma czym go zastąpić – stała plansza zamiast czarnego ekranu; aplikacja ponawia sama
    @Published var noSignal: String?
    private var deadAt = Date.distantPast
    private var deadTries = 0
    private var deadRetry = false
    // pomiar startu kanału
    private var engineAt: Date?
    private var startLogged = false
    private var starts: [(name: String, total: Double, text: String)] = []

    private func markDead(_ why: String) {
        guard kind == .live else { return }
        if noSignal == nil { dlog("odtwarzacz", "brak sygnału: \(why) – plansza na ekranie, ponawiam sam co \(deadTries < 6 ? 20 : 60) s") }
        noSignal = why; starting = false; deadAt = Date()
    }

    /// Pierwszy obraz kanału: koniec stanu „włączam” i zapis, ile trwały kolejne etapy startu.
    private func startDone(_ now: Date) {
        guard kind == .live else { return }
        starting = false; noSignal = nil; deadTries = 0
        PlayerModel.recentFail[qKey] = nil
        guard !startLogged else { return }
        startLogged = true
        let total = now.timeIntervalSince(sessionAt)
        let gate = source?.gateWaited ?? 0
        func since(_ d: Date?) -> String { d.map { "\($0.timeIntervalSince(sessionAt).s1) s" } ?? "–" }
        let text = "obraz po \(total.s1) s (czekanie na zwolnienie połączenia \(gate.s1) s, pierwsze dane po \(since(firstDataAt)), wybór odtwarzacza po \(since(engineAt)), odtwarzacz otwarty po \(since(openedAt)); \(engineName))"
        dlog("odtwarzacz", "start kanału „\(title)”: " + text)
        starts.append((title, total, text)); if starts.count > 15 { starts.removeFirst() }
        SourceStats.shared.start(qKey, srcName, srcAcct, total)
    }
    private var zapWork: DispatchWorkItem?

    /// ▲▼: przy szybkim przełączaniu odtwarzacz i połączenie z dostawcą otwierają się dopiero na kanale,
    /// na którym pilot się zatrzymał (0,35 s) – wcześniej każde wciśnięcie zamykało i otwierało odtwarzacz
    /// (VLC bywa niestabilny przy zamykaniu w trakcie buforowania), a konto z limitem 1 połączenia dostawało serię połączeń.
    func zap(_ d: Int) {
        guard kind == .live, !list.isEmpty else { return }
        // gdy gra zapasowe źródło spoza listy (inny kanał-bliźniak albo inne konto), liczymy od miejsca, z którego je włączono
        let n: Channel
        if let i = listIndex { n = list[(i + d + list.count) % list.count] } else { n = list[0] }
        zapPreview = n; zapEpg = nil
        Task { [weak self] in
            let e = await NowEpg.shared.cached(n.id)
            await MainActor.run { [weak self] in if self?.zapPreview == n { self?.zapEpg = e } }
        }
        zapWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.zapPreview == n, self.kind == .live else { return }
            self.altTried = []
            self.playLive(n, in: self.list)
        }
        zapWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    func switchAlt(auto: Bool = false, why: String = "Kanał się zacinał") {
        guard kind == .live, let ch = channel else { return }
        let cand = alts.filter { canTry($0) }
        guard let n = cand.first ?? alts.first else { flash("Brak zapasowych źródeł tego kanału"); return }
        altTried.insert(n.id); altTriedAt[n.id] = Date(); lastAltSwitch = Date()
        dlog("odtwarzacz", (auto ? "automatycznie: " : "") + "zapasowe źródło „\(n.ch.name)”\(n.profile.map { " (konto „\($0.name)”)" } ?? "") zamiast „\((srcCh ?? ch).name)”")
        flash((auto ? "\(why) – " : "") + "przełączam na zapasowe źródło" + (n.profile.map { " z konta „\($0.name)”" } ?? ""))
        let l = list
        if n.profile == nil { playLive(n.ch, in: l) } else { playLive(ch, in: l, source: n) }
    }

    /// Awaryjnie: VLC łączy się z serwerem dostawcy sam (bez naszego bufora). Jedno połączenie – nasze źródło jest zamykane.
    private func directPlay(_ why: String) {
        guard let lu = liveURL() else { return }
        dlog("odtwarzacz", "\(why) – odtwarzam bezpośrednio z serwera dostawcy")
        directFallback = true
        source?.stop(); source = nil
        dropAV()
        let m = VLCMedia(url: lu)
        m.addOption(":network-caching=\(Int(max(3000, target * 1000)))")
        m.addOption(":http-user-agent=\(playerUserAgent)")
        m.addOption(":http-reconnect")
        if Store.shared.settings.deinterlace { m.addOption(":deinterlace=-1"); m.addOption(":deinterlace-mode=yadif2x") }
        vlc.media = m; vlc.play(); vlcOpened = true; openedAt = Date(); pictureLogged = false
    }

    private func sourceFailed(_ why: String) {
        PlayerModel.markFailed(qKey)
        guard kind == .live else { return }
        if Store.shared.settings.autoAlt, alts.contains(where: { canTry($0) }) { switchAlt(auto: true, why: "Źródło nie działa u dostawcy"); return }
        if !directFallback, let lu = liveURL() {
            // ostatnia próba: odtwarzanie bezpośrednio przez VLC (np. serwer wymaga HLS)
            directFallback = true
            dlog("odtwarzacz", "źródło nie odpowiada (\(why)) – próbuję odtworzyć bezpośrednio (HLS)")
            source?.stop(); source = nil
            dropAV()
            let u = URL(string: lu.absoluteString.replacingOccurrences(of: ".ts", with: ".m3u8"))!
            let m = VLCMedia(url: u)
            m.addOption(":network-caching=\(Int(target * 1000))")
            vlc.media = m; vlc.play(); vlcOpened = true; openedAt = Date(); pictureLogged = false
            return
        }
        flash("Kanał nie odpowiada: \(why)", 8)
        markDead(why)
    }

    // MARK: filmy i seriale
    private var vodURL: URL?
    private var vodName = ""
    private var vodSE: (Int, Int)?
    private var subsChecked = false
    @Published var subsInfo = ""

    private var vodTitle = ""
    private var vodGen = 0
    private var vodRetries = 0
    private var vodLastPos: Double = 0
    private var subShift: Double = 0
    private var subTimer: Timer?
    private var subClockT: Int32 = -1
    private var subClockAt = Date()
    private let subs = SubsDisplay.shared

    /// Polskie napisy: najpierw ścieżka wbudowana w plik, potem OpenSubtitles z automatycznym dopasowaniem.
    /// `force` – także gdy dźwięk jest po polsku; `next` – inne napisy niż dobrane dotąd.
    func polishSubs(force: Bool, next: Bool = false) {
        guard kind == .vod, let url = vodURL, let key = vodKey else { return }
        let aud = audioTracks.first { $0.0 == vlc.currentAudioTrackIndex }?.1.lowercased() ?? ""
        let nameL = vodName.lowercased()
        let plPrefix = vodName.range(of: #"^\s*PL\s*(\||:|-)"#, options: .regularExpression) != nil   // dostawca oznacza tak filmy z polskim dźwiękiem
        let polishAudio = aud.contains("pol") || aud.contains("[pl") || nameL.contains("lektor") || nameL.contains("dubbing") || plPrefix
        dlog("napisy", "dźwięk: „\(aud)” – \(polishAudio ? "polski" : "nie rozpoznano polskiego"); wbudowane napisy: \(subTracks.map { $0.1 }.joined(separator: ", "))")
        if polishAudio && !force { return }
        if !next, let t = subTracks.first(where: { let n = $0.1.lowercased(); return $0.0 >= 0 && (n.contains("pol") || n.contains("[pl")) }) {
            subs.clear()
            vlc.currentVideoSubTitleIndex = t.0
            subsInfo = "wbudowane: \(t.1)"; flash("Napisy polskie (wbudowane)")
            return
        }
        let s = Store.shared.settings
        let name = vodName, se = vodSE, dur = duration, g = vodGen
        Task { [weak self] in
            let m = await MetaService.shared.get(name: name, series: se != nil, omdbKey: nil)
            let r = await SubsService.shared.fetch(cacheKey: key, name: name, alt: [m.title, m.original].compactMap { $0 }, url: url, season: se?.0, episode: se?.1,
                                                   duration: dur, key: s.osKey, user: s.osUser, pass: s.osPass, next: next, force: force)
            await MainActor.run { [weak self] in
                guard let self = self, self.kind == .vod, self.vodGen == g else { return }
                if let r = r {
                    self.vlc.currentVideoSubTitleIndex = -1
                    self.subs.load(r.cues)
                    self.startSubTimer()
                    self.subsInfo = r.how + (r.release.isEmpty ? "" : ": \(r.release)")
                    self.flash("Napisy polskie – " + r.how + (r.sure ? "" : ". W razie przesunięcia: Napisy → wcześniej/później albo „Inne napisy”."), r.sure ? 4 : 7)
                } else if s.osKey.isEmpty {
                    if force { self.flash("Brak klucza OpenSubtitles – wpisz go w ustawieniach z przeglądarki", 6) }
                } else if force { self.flash("Nie znaleziono polskich napisów do tego tytułu", 5) }
            }
        }
    }

    private func startSubTimer() {
        subTimer?.invalidate()
        subClockT = -1
        subTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, self.kind == .vod, self.subs.active else { return }
            // VLC podaje czas skokami co ok. 0,3 s – między skokami dopowiadamy go zegarem
            let t = self.vlc.time.intValue
            let now = Date()
            if t != self.subClockT { self.subClockT = t; self.subClockAt = now }
            let extra = self.paused ? 0 : min(now.timeIntervalSince(self.subClockAt), 0.4)
            self.subs.update(Double(t) / 1000 + extra - self.subShift)
        }
    }

    /// przesunięcie napisów w sekundach (dodatnie = później); zapamiętywane dla tego filmu/odcinka
    func shiftSubs(_ by: Double) {
        if subs.active {
            subShift = ((subShift + by) * 10).rounded() / 10
            if let k = vodKey {
                var d = UserDefaults.standard.dictionary(forKey: "subShift") as? [String: Double] ?? [:]
                if subShift == 0 { d[k] = nil } else { d[k] = subShift }
                if d.count > 300 { d.removeAll(); if subShift != 0 { d[k] = subShift } }
                UserDefaults.standard.set(d, forKey: "subShift")
            }
            flash(String(format: "Napisy: %+.1f s", subShift), 2)
        } else {
            vlc.currentVideoSubTitleDelay += Int(by * 1_000_000)
            flash(String(format: "Napisy: %+.1f s", Double(vlc.currentVideoSubTitleDelay) / 1_000_000), 2)
        }
    }
    func subsOff() { vlc.currentVideoSubTitleIndex = -1; subs.clear(); subsInfo = "" }

    // MARK: serial w odtwarzaczu (panel odcinków, następny odcinek)
    @Published var vodSeries: Series?
    @Published var vodEpisodes: [Episode] = []
    @Published var vodImage: String?
    @Published var rate: Float = 1
    var vodShowName: String { vodName }
    var vodSeasonEp: (Int, Int)? { vodSE }
    var vodEpisode: Episode? { guard let k = vodKey, k.hasPrefix("e") else { return nil }; let id = String(k.dropFirst()); return vodEpisodes.first { $0.id == id } }
    var nextEpisode: Episode? {
        guard let c = vodEpisode, let i = vodEpisodes.firstIndex(of: c), i + 1 < vodEpisodes.count else { return nil }
        return vodEpisodes[i + 1]
    }
    var subShiftNow: Double { subs.active ? subShift : Double(vlc.currentVideoSubTitleDelay) / 1_000_000 }
    var audioName: String { audioTracks.first { $0.0 == vlc.currentAudioTrackIndex }?.1 ?? "" }
    var subName: String {
        if subs.active { return "polskie (\(subsInfo.components(separatedBy: ":").first ?? "pobrane"))" }
        let i = vlc.currentVideoSubTitleIndex
        return i < 0 ? "wyłączone" : (subTracks.first { $0.0 == i }?.1 ?? "włączone")
    }

    func playEpisode(_ e: Episode) {
        guard let s = vodSeries, let p = Store.shared.profile else { return }
        playVOD(url: Xtream(p: p).episodeURL(e), title: "\(s.name) – S\(e.season)E\(e.num) \(e.title)", key: "e\(e.id)", name: s.name, season: e.season, episode: e.num,
                image: s.icon, series: s, episodes: vodEpisodes)
    }

    func setRate(_ r: Float) {   // rateLabel – niżej, poza klasą
        rate = r
        vlc.rate = r
        flash("Szybkość " + rateLabel(r), 2)
    }

    func playVOD(url: URL, title: String, key: String, name: String? = nil, season: Int? = nil, episode: Int? = nil, image: String? = nil,
                 series: Series? = nil, episodes: [Episode] = []) {
        stopAll(keepKind: true)
        vodSeries = series; vodEpisodes = episodes; vodImage = image ?? Store.shared.recentVod.first { $0.key == key }?.image; rate = 1
        if episodes.isEmpty, season != nil, let n = name {
            // odcinek włączony z „Ostatnio oglądane” albo przyciskiem Play – serial i listę odcinków dobieramy sami
            let s = series ?? MainActor.assumeIsolated { Library.shared.series.first { $0.name == n } }
            if let s = s, let p = Store.shared.profile {
                vodSeries = s
                if vodImage == nil { vodImage = s.icon }
                let g = vodGen + 1
                Task { [weak self] in
                    let eps = (try? await Xtream(p: p).episodes(s.id)) ?? []
                    await MainActor.run { [weak self] in if let self = self, self.vodGen == g { self.vodEpisodes = eps } }
                }
            }
        }
        let old = Store.shared.recentVod.first { $0.key == key }
        Store.shared.touchVod(Store.RecentVod(key: key, title: title, image: image ?? old?.image, url: url.absoluteString, name: name ?? title, season: season, episode: episode))
        vodGen += 1
        vodURL = url; vodTitle = title; vodName = name ?? title; vodSE = season.flatMap { s in episode.map { (s, $0) } }; subsChecked = false; subsInfo = ""
        subs.clear(); subShift = (UserDefaults.standard.dictionary(forKey: "subShift") as? [String: Double])?[key] ?? 0
        kind = .vod; channel = nil; self.title = title; vodKey = key; fullscreen = true; pictureLogged = false; openedAt = Date()
        useAV = false; avView.isHidden = true; videoView.isHidden = false; engineName = "VLC"
        vodResume = Store.shared.resume[key] ?? 0
        vodRetries = 0; vodLastPos = 0; duration = 0
        stalls = []; sessionAt = Date()
        dlog("odtwarzacz", "film/odcinek „\(title)”" + (vodResume > 30 ? " – wznawiam od \(Int(vodResume)) s" : ""))
        let s = Store.shared.settings
        let g = vodGen
        if s.autoSubs && !s.osKey.isEmpty {
            // skrót pliku (do doboru napisów) liczymy przed startem – w trakcie filmu nie otwieramy drugiego połączenia do dostawcy
            Task { [weak self] in
                await SubsService.shared.prepareHash(url)
                await MainActor.run { [weak self] in
                    guard let self = self, self.kind == .vod, self.vodGen == g else { return }
                    self.openVOD(url)
                }
            }
        } else { openVOD(url) }
    }

    private func openVOD(_ url: URL) {
        vlc.rate = rate
        let m = VLCMedia(url: url)
        m.addOption(":network-caching=3000")
        m.addOption(":http-reconnect")
        vlc.media = m
        vlc.play()
        vlcOpened = true; lastT = -1; lastMove = Date(); openedAt = Date(); pictureLogged = false
        startTimer()
        if subs.active { startSubTimer() }
    }

    /// Pauza na żywo ma jasne zasady: do 40 s wznowienie od miejsca pauzy (oglądasz z opóźnieniem, bez samoczynnych
    /// przeskoków, do czasu „Wróć do nadawania” albo zmiany kanału); dłuższa – powrót do nadawania, bo pamięć kanału
    /// sięga ok. 50 s wstecz.
    @Published var timeshift = false
    private var pausedAt = Date()
    func togglePause() {
        let was = paused
        if useAV {
            if av.timeControlStatus == .paused { av.play(); paused = false } else { av.pause(); paused = true }
        } else if vlc.isPlaying { vlc.pause(); paused = true } else { vlc.play(); paused = false }
        guard kind == .live else { return }
        if !was && paused { pausedAt = Date() }
        else if was && !paused {
            let d = Date().timeIntervalSince(pausedAt)
            if d > 40 {
                dlog("odtwarzacz", "pauza trwała \(Int(d)) s – dłużej niż pamięć kanału, wracam do nadawania")
                backToLive()
                flash("Pauza trwała dłużej niż pamięć kanału – wracam do nadawania", 5)
            } else if d > 3 {
                timeshift = true
                dlog("odtwarzacz", "wznowienie po pauzie \(Int(d)) s – odtwarzanie z opóźnieniem do czasu powrotu do nadawania")
                flash("Oglądasz ok. \(Int(d)) s za nadawaniem. Powrót: ▶ opcje → „Wróć do nadawania”", 6)
            }
        }
    }
    /// Ten sam kanał i to samo źródło od nowa, przy nadawaniu.
    func backToLive() {
        guard kind == .live, let ch = channel else { return }
        let alt: Alt? = srcProfile.flatMap { pr in srcCh.map { Alt(ch: $0, profile: pr) } }
        let keep = altTried
        playLive(ch, in: list, source: alt)
        altTried = keep
    }
    // tor VLC: szacowane dodatkowe opóźnienie od otwarcia (suma zacięć) i jednorazowy powrót bliżej nadawania po zacięciu
    private var vlcLagExtra = 0.0
    private var vlcCatchAt: Date?
    private var vlcCatchLast = Date.distantPast
    func seek(_ by: Double) {
        guard kind == .vod else { return }
        let t = max(0, Double(vlc.time.intValue) / 1000 + by)
        vlc.time = VLCTime(int: Int32(t * 1000))
        flash(by > 0 ? "+\(Int(by)) s" : "\(Int(by)) s", 1.2)
    }

    // MARK: ścieżki
    var audioTracks: [(Int32, String)] { useAV ? [] : tracks(vlc.audioTrackIndexes, vlc.audioTrackNames) }
    var subTracks: [(Int32, String)] { useAV ? [] : tracks(vlc.videoSubTitlesIndexes, vlc.videoSubTitlesNames) }
    private func tracks(_ idx: [Any]?, _ names: [Any]?) -> [(Int32, String)] {
        let i = (idx ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
        let n = (names ?? []).map { "\($0)" }
        return zip(i, n).map { ($0, $1) }
    }
    func setAudio(_ i: Int32) { vlc.currentAudioTrackIndex = i }
    func setSub(_ i: Int32) { vlc.currentVideoSubTitleIndex = i }

    func stop() { zapWork?.cancel(); zapWork = nil; zapPreview = nil; stopAll(keepKind: false) }

    private func stopAll(keepKind: Bool) {
        saveSession()
        if !keepKind { SourceStats.shared.save() }
        timer?.invalidate(); timer = nil
        subTimer?.invalidate(); subTimer = nil
        epgTask?.cancel()
        if vlcOpened { vlc.stop() }
        vlcOpened = false
        if avOpened { av.pause(); av.replaceCurrentItem(with: nil) }
        avOpened = false; useAV = false; paused = false
        source?.stop(); source = nil
        cancelAltCheck()
        if !keepKind { kind = .none; channel = nil; fullscreen = false; _ = Hub.shared.reset(); resetDisplay(); starting = false; noSignal = nil }
        // przy przełączaniu kanałów zapis jest odkładany (jeden na serię zmian); przy wyjściu – od razu
        if keepKind { Store.shared.saveRuntimeSoon() } else { Store.shared.saveRuntime() }
    }

    private func saveSession() {
        if kind == .live, channel != nil {
            // typowa przerwa w dostawie u tego dostawcy (średnia krocząca z sesji dłuższych niż 20 s)
            if let src = source, Date().timeIntervalSince(sessionAt) > 20 {
                var d = UserDefaults.standard.dictionary(forKey: "provGap") as? [String: Double] ?? [:]
                let g = min(src.maxGapSession, 15)
                d[provKey] = (d[provKey] ?? g) * 0.6 + g * 0.4
                UserDefaults.standard.set(d, forKey: "provGap")
                dlog("odtwarzacz", "dostawca: największa przerwa w tej sesji \(g.s1) s, typowa dla konta \((d[provKey] ?? 0).s1) s")
            }
            Store.shared.qAdd(qKey, minutes: Date().timeIntervalSince(minuteAt) / 60)
            // postój trwający w chwili zakończenia też jest zacięciem (dotąd sesja zakończona stojącym obrazem miała „zacięcia: 0”)
            if let s0 = stallStart {
                let d = Date().timeIntervalSince(s0)
                if d >= 1.5 { stalls.append((s0, d, true, "źródło przestało nadawać")); SourceStats.shared.stall(qKey, srcName, srcAcct, d) }
            }
            let total = stalls.reduce(0) { $0 + $1.dur }
            dlog("odtwarzacz", "koniec oglądania „\(title)”: \(Int(Date().timeIntervalSince(sessionAt))) s, zacięcia: \(stalls.count) (\(total.s1) s), krótkie przycięcia: \(microN) (\(microSec.s1) s)")
        }
        if kind == .vod, let k = vodKey {
            let t = max(Double(vlc.time.intValue) / 1000, vodLastPos), len = duration
            Store.shared.resume[k] = (len > 0 && t > len - 120) ? 0 : t
            if len > 0 { Store.shared.lengths[k] = len }
        }
    }

    // MARK: pętla nadzoru (co 0,25 s)
    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        #if os(macOS)
        timer?.tolerance = 0.05   // Mac na baterii: system może łączyć wybudzenia; rytm nadzoru bez zmian (Apple TV bez zmian)
        #endif
    }

    private func setStalled(_ v: Bool) { stalled = v; if stats.stalled != v { stats.stalled = v } }

    private func flash(_ s: String, _ secs: Double = 4) {
        notice = s; noticeUntil = Date().addingTimeInterval(secs)
    }

    private func tick() {
        let now = Date()
        if !notice.isEmpty && now > noticeUntil { notice = "" }
        // stan „włączam” nie może wisieć bez końca (np. kanał radiowy bez obrazu)
        if starting, now.timeIntervalSince(sessionAt) > 20 { starting = false }
        // brak sygnału: ciche ponawianie – co 20 s, po sześciu próbach co minutę; co trzecią próbę także źródła zapasowe
        if kind == .live, noSignal != nil, let ch = channel, now.timeIntervalSince(deadAt) > (deadTries < 6 ? 20 : 60) {
            deadTries += 1; deadAt = now
            dlog("odtwarzacz", "brak sygnału – ponowna próba \(deadTries)")
            if deadTries % 3 == 0 { altTried = [] }
            deadRetry = true
            playLive(ch, in: list)
            deadRetry = false
            return
        }
        // napis „Buforowanie” dopiero po 2,5 s faktycznego postoju – krótkie przestoje odtwarzacza nie przeszkadzają w oglądaniu
        if let s = stallStart, !stalled, now.timeIntervalSince(s) > 2.5 { setStalled(true) }
        // Uszkodzony dźwięk u dostawcy: od razu zapasowe źródło, a gdy go nie ma – obraz przez VLC i jasny komunikat.
        if kind == .live, !audioBadHandled, !directFallback, HLS.shared.audioBroken {
            audioBadHandled = true
            if Store.shared.settings.autoAlt, alts.contains(where: { canTry($0) }) {
                dlog("odtwarzacz", "uszkodzony dźwięk u dostawcy – przełączam na zapasowe źródło")
                switchAlt(auto: true, why: "Uszkodzony dźwięk u dostawcy")
                flash("Dostawca nadaje to źródło z uszkodzonym dźwiękiem – przełączam na zapasowe", 8)
                return
            }
            flash("Dostawca nadaje ten kanał z uszkodzonym dźwiękiem – obraz bez dźwięku (to nie jest wina aplikacji)", 12)
            if let id = channel?.id { vlcOnly.insert(id) }
            if avOpened && !pictureLogged { fallbackToVLC("uszkodzony dźwięk u dostawcy – odtwarzacz Apple nie ruszy"); return }
        }
        // Gdy źródło właśnie ponawia połączenie (czeka na zwolnienie połączenia u dostawcy albo dopiero co się połączyło),
        // dajemy mu dokończyć – najwyżej do 15 s. Raport 3.9.0: ponowne połączenie ruszyło 0,7 s przed limitem i kanał
        // niepotrzebnie przeszedł na inne konto.
        if kind == .live, !vlcOpened, !avOpened, !Hub.shared.hasData, !directFallback, !noDataHandled, !placeholder, source?.gateWaiting != true,
           // serwer przed chwilą przyjął połączenie (HTTP 200) – kanał właśnie się u niego uruchamia, dane przyjdą za moment
           !((source?.sinceResponse ?? 99) < 6 && now.timeIntervalSince(sessionAt) < 25),
           now.timeIntervalSince(sessionAt) - (source?.gateWaited ?? 0) > noDataLimit,   // czekanie na zwolnienie połączenia to nie „brak danych”
           !(source?.retryInProgress == true && now.timeIntervalSince(sessionAt) < 15) {
            noDataHandled = true
            PlayerModel.markFailed(qKey)
            ttfbNote(provKey, noDataLimit * 1.5)
            dlog("odtwarzacz", "źródło „\(title)” nie przysłało danych przez \(noDataLimit.s1) s")
            if alts.contains(where: { canTry($0) }) { switchAlt(auto: true, why: "Kanał nie odpowiada u dostawcy"); return }
            flash("Ten kanał nie odpowiada u dostawcy", 8)
            markDead("kanał nie odpowiada u dostawcy")
        }
        if kind == .live && !vlcOpened && !Hub.shared.hasData { return }
        memoryWatch(now)
        // Strażnik ostatniej szansy: obraz stoi od 15 s, choć dane od dostawcy płyną – żadna z wcześniejszych reakcji nie pomogła.
        // Kanał uruchamiamy od nowa (najwyżej raz na minutę), zamiast zostawiać zamrożony obraz.
        if kind == .live, !paused, let s = stallStart, now.timeIntervalSince(s) > 15, now.timeIntervalSince(rescueAt) > 60,
           (source?.recentGap(within: 6) ?? 99) < 3, let ch = channel {
            rescueAt = now
            // Raport 3.12.0: dane „płynęły”, ale porcjami co 2–4 s i wolniej, niż trwa obraz – ponowne uruchomienie tego samego
            // źródła nic nie dawało (trzy razy z rzędu). Gdy jest zapasowe źródło, przechodzimy na nie.
            if Store.shared.settings.autoAlt, alts.contains(where: { canTry($0) }) {
                dlog("odtwarzacz", "strażnik: obraz stoi od \(Int(now.timeIntervalSince(s))) s, źródło nie nadąża z wysyłaniem obrazu – przechodzę na zapasowe")
                stalls.append((s, now.timeIntervalSince(s), true, "źródło nie nadąża z wysyłaniem obrazu"))
                switchAlt(auto: true, why: "Źródło nie nadąża z wysyłaniem obrazu")
                return
            }
            dlog("odtwarzacz", "strażnik: obraz stoi od \(Int(now.timeIntervalSince(s))) s, choć dane od dostawcy płyną – uruchamiam kanał od nowa")
            if !useAV { vlcFailedHere("obraz stał mimo płynących danych") }
            let alt: Alt? = srcProfile.flatMap { pr in srcCh.map { Alt(ch: $0, profile: pr) } }
            playLive(ch, in: list, source: alt)
            rescueAt = now
            return
        }
        if kind == .live {
            if firstDataAt == nil, Hub.shared.hasData { firstDataAt = now; ttfbNote(provKey, now.timeIntervalSince(sessionAt)) }
            // wybór odtwarzacza, gdy znana jest tabela strumieni kanału (albo po 3 s bez niej)
            if !engineDecided, !directFallback, let f = firstDataAt {
                let pref = enginePref
                let compat = HLS.shared.avCompatible
                let il = HLS.shared.isInterlaced
                // rodzaj klatek kluczowych znamy po dwóch pierwszych (serwer wysyła je od razu w pierwszej porcji) – czekamy najwyżej 0,6 s
                let waitKind = compat == true && (HLS.shared.noIDR == nil && HLS.shared.codecName == "H.264" || !HLS.shared.audioKnown || HLS.shared.longGop == nil) && now.timeIntervalSince(f) < 0.6
                if (compat != nil && !waitKind) || now.timeIntervalSince(f) > 3 {
                    engineDecided = true; engineAt = now
                    stats.codec = HLS.shared.codecName + (il == true ? " · przeplot" : "")
                    // Obraz z przeplotem zostaje w odtwarzaczu Apple (sprzętowe dekodowanie), ale bez zmian tempa – patrz tickAV.
                    // Strumień bez pełnych klatek kluczowych (IDR): odtwarzacz Apple gra na nim sam dźwięk na czarnym ekranie
                    // (potwierdzone w raportach na kilku kanałach obu kont) – taki kanał idzie od razu przez VLC.
                    let noIdr = HLS.shared.noIDR == true
                    if noIdr && pref == "auto" { dlog("odtwarzacz", "strumień bez klatek IDR – używam VLC (odtwarzacz Apple nie pokazuje na nim obrazu)") }
                    // Rzadkie klatki kluczowe (co 5–10 s): VLC gra strumień bezpośrednio, bez dzielenia na odcinki – start w ułamku
                    // sekundy i małe opóźnienie. Odtwarzacz Apple na takich kanałach startował do 9 s i trzymał się 20–30 s za nadawaniem.
                    let longGop = HLS.shared.longGop == true || longGopChannels.contains(qKey)
                    if longGop && !noIdr && pref == "auto" { dlog("odtwarzacz", "rzadkie klatki kluczowe (\(HLS.shared.gopInfo.isEmpty ? "ponad 3,5 s" : HLS.shared.gopInfo)) – używam VLC: szybszy start i mniejsze opóźnienie") }
                    // Stabilne źródło (ostatnio co najmniej 10 minut równego napływu bez zacięć): VLC gra bliżej nadawania niż
                    // odtwarzacz Apple, który trzyma się co najmniej 3 odcinki listy za nadawaniem (w raportach 5–15 s).
                    let nowS = Date().timeIntervalSince1970
                    let stable = stableSrc[qKey].map { nowS - $0 < 14 * 86400 } ?? false
                    let bad = vlcBad[qKey].map { nowS - $0 < 3 * 86400 } ?? false
                    // Wyłączone na życzenie widza (3.18.2): ok. 2 s mniej opóźnienia nie jest warte mniejszego zapasu –
                    // pierwszeństwo ma stabilność. Mechanizm zostaje w kodzie, gdyby trzeba było do niego wrócić.
                    vlcByStable = PlayerModel.stableVlcEnabled && pref == "auto" && compat == true && !noIdr && !longGop && il != true && stable && !bad && mode != .stable
                    if vlcByStable { dlog("odtwarzacz", "źródło ostatnio stabilne – używam VLC, żeby grać bliżej nadawania (zapas \(target.s1) s + bufor VLC 1,0 s)") }
                    useAV = pref == "apple" || (pref != "vlc" && compat == true && !noIdr && !longGop && !vlcByStable && !vlcOnly.contains((srcCh ?? channel)?.id ?? -1))
                    dlog("odtwarzacz", "\(HLS.shared.describe) – używam: \(useAV ? "odtwarzacz Apple" : "VLC") (ustawienie: \(pref))")
                    if useAV {
                        if HLS.shared.noIDR == true {
                            avMode = HLS.StartMode(rawValue: UserDefaults.standard.string(forKey: "noIdrMode") ?? "") ?? .head
                            dlog("odtwarzacz", "strumień bez klatek IDR – start w trybie „\(avMode.rawValue)”, bez przeskoków i zmian tempa")
                        } else { avMode = .normal }
                        openAV()
                    }
                }
            }
            // VLC: w trybie stabilnym od początku bufora, w pozostałych po uzbieraniu początkowego zapasu
            if engineDecided, !useAV, !vlcOpened, !directFallback, let f = firstDataAt {
                // start, gdy pierwsza porcja od serwera została odebrana (zwykle ok. 0,5 s), najpóźniej po 1,5 s
                if mode == .stable { openVLC(back: -1) } else if (now.timeIntervalSince(f) > 0.5 && HLS.shared.settled) || now.timeIntervalSince(f) > 1.5 {
                    let have = Hub.shared.bufferedSeconds
                    // Kanał znany z nadawania porcjami co kilka sekund: VLC otwarty z małym zapasem zacinałby się przy każdej
                    // porcji. Czekamy, aż zbierze się zapas pokrywający taką przerwę (dłuższy start, potem płynnie).
                    let known = source?.knownGap ?? 0
                    if known >= 4, have < min(target, known + 1.5) - 0.5, now.timeIntervalSince(f) < known + 4 {
                        if !burstWaitLogged { burstWaitLogged = true; dlog("odtwarzacz", "kanał nadaje porcjami (przerwy do \(known.s1) s) – zbieram zapas przed startem") }
                        return
                    }
                    dlog("odtwarzacz", "start: serwer przysłał \(have.s1) s zapasu, zostawiam \(min(have, target).s1) s")
                    openVLC(back: target)
                }
            }
            if now.timeIntervalSince(minuteAt) >= 60 { Store.shared.qAdd(qKey, minutes: now.timeIntervalSince(minuteAt) / 60); minuteAt = now }
        }
        if kind == .live, stats.fps == 0, pictureLogged { let f = HLS.shared.frameRate; if f > 0 { fpsKnown(f) } }
        // Miernik napływu (co 15 s): ile sekund obrazu przyszło w tym czasie. Poniżej 100% zapas musi się skończyć, choć
        // „dane płyną” – to odróżnia źródło, które nie nadąża, od usterki po naszej stronie (odcinki, odtwarzacz).
        if kind == .live, !directFallback, firstDataAt != nil, now.timeIntervalSince(flowAt) >= 15 {
            let wall = now.timeIntervalSince(flowAt)
            let f = HLS.shared.flowSample()
            if flowAt != .distantPast, wall < 40 {
                let pct = Int((f.media / wall * 100).rounded())
                flowHist.append(pct); if flowHist.count > 240 { flowHist.removeFirst() }
                SourceStats.shared.window(qKey, srcName, srcAcct, minutes: wall / 60, pct: pct, gap: source?.recentGap(within: wall) ?? 0)
                // ocena z dwóch okien (30 s): źródło nadające porcjami co 10 s daje na przemian ok. 67% i 131%, choć nadąża
                let pct2 = (pct + prevPct) / 2
                prevPct = pct
                // przerwy w dostawie zapamiętujemy także wtedy, gdy nie skończyły się wykrytym zacięciem
                let g90 = source?.recentGap(within: 90) ?? 0
                if g90 >= 3 { gapRemember(g90); source?.knownGap = max(source?.knownGap ?? 0, g90) }
                // VLC gra z zapasem mniejszym niż przerwy tego źródła: obraz zacina się przy każdej porcji. Jednorazowo
                // otwieramy go ponownie z właściwym zapasem (obraz cofa się o kilka sekund), nie częściej niż raz na 2 minuty.
                if !useAV, vlcOpened, !directFallback, !timeshift, !paused, mode != .stable, g90 >= 3 {
                    let lagNow = vlcBack + vlcLagExtra, have = Hub.shared.bufferedSeconds
                    if g90 > lagNow - 1, target - lagNow >= 3, have >= min(target, g90 + 2), now.timeIntervalSince(vlcDeepenAt) > 120 {
                        vlcDeepenAt = now
                        dlog("odtwarzacz", "VLC: zapas ok. \(lagNow.s1) s jest mniejszy niż przerwy tego źródła (\(g90.s1) s) – otwieram ponownie z zapasem \(min(target, have).s1) s")
                        openVLC(back: min(target, have)); pictureLogged = true
                    }
                }
                // 10 minut bez zacięć: źródło zapamiętane jako stabilne (następnym razem zagra przez VLC).
                // Nie wymagamy równego napływu: raport 3.18.0 – źródło nadające porcjami co ok. 5 s grało 19 minut bez
                // jednego zacięcia, a i tak nie zostało uznane. Zapas VLC i tak jest dobierany do przerw źródła.
                if PlayerModel.stableVlcEnabled, !stableLogged, now.timeIntervalSince(cleanSince) >= 600 {
                    stableLogged = true
                    stableSrc[qKey] = now.timeIntervalSince1970
                    if stableSrc.count > 400 { stableSrc = stableSrc.filter { now.timeIntervalSince1970 - $0.value < 14 * 86400 } }
                    UserDefaults.standard.set(stableSrc, forKey: "stableSrc")
                    dlog("odtwarzacz", "źródło od 10 minut bez zacięć – zapamiętane jako stabilne (następnym razem VLC, bliżej nadawania)")
                }
                if pct2 < 90 { healthySince = now }
                else if mode != .stable, now.timeIntervalSince(healthySince) >= 300, now.timeIntervalSince(relaxAt) >= 300 {
                    // Źródło od 5 minut nadąża i nie było zacięcia: zapas podniesiony po wcześniejszych kłopotach (pamiętany dotąd
                    // sztywno 3 h) wraca do tego, czego źródło faktycznie potrzebuje – największa przerwa w dostawie z tych 5 minut + 1,5 s.
                    relaxAt = now
                    let g5 = source?.recentGap(within: 300) ?? 0
                    let old = target
                    let want = max(0, g5 + 1.5 - mode.base)
                    if (Store.shared.latExtra[chKey] ?? 0) > want + 1 || (Store.shared.gapMem[chKey]?.s ?? 0) > g5 + 1 {
                        Store.shared.latExtra[chKey] = want > 0.5 ? want : nil
                        Store.shared.gapMem[chKey] = g5 >= 1.5 ? GapMem(s: g5, at: Date()) : nil
                        let new = target
                        if old - new >= 2 {
                            dlog("odtwarzacz", "źródło od 5 min nadąża bez zacięć (największa przerwa w dostawie \(g5.s1) s) – zapas docelowy \(old.s1) s → \(new.s1) s")
                            trimAt = now
                        }
                    }
                }
                dlog("napływ", "\(f.media.s1) s obrazu w \(wall.s1) s (\(pct)%)\(pct2 < 88 ? " – ŹRÓDŁO NIE NADĄŻA (średnio \(pct2)% z 30 s)" : ""); odcinki: \(f.closes), najdłuższy \(f.maxSeg.s1) s, najdłuższa przerwa między odcinkami \(f.maxWait.s1) s (lista: odcinek docelowy \(HLS.shared.targetDuration) s)")
            }
            flowAt = now
        }
        if useAV && kind == .live, enginePref == "auto", !longGopSwitched, let f = firstDataAt, now.timeIntervalSince(f) < 20, HLS.shared.longGop == true {
            longGopSwitched = true
            longGopChannels.insert(qKey)
            fallbackToVLC("rzadkie klatki kluczowe (\(HLS.shared.gopInfo.isEmpty ? "ponad 3,5 s" : HLS.shared.gopInfo)) – przełączam na VLC (zapamiętane dla tego kanału)")
            return
        }
        if standbyTick(now) { return }
        if useAV && kind == .live { tickAV(now); return }
        guard vlcOpened else { return }
        let st = vlc.state
        let t = vlc.time.intValue
        let sz = vlc.videoSize
        if sz != videoSize { videoSize = sz; stats.videoSize = sz }
        if st != lastState {
            dlog("vlc", "stan: \(stateName(st))")
            lastState = st
        }
        if !pictureLogged && sz.width > 0 {
            pictureLogged = true
            startDone(now)
            dlog("vlc", "obraz \(Int(sz.width))x\(Int(sz.height)) po \(now.timeIntervalSince(openedAt).s1) s")
        } else if !pictureLogged && now.timeIntervalSince(openedAt) > 12 && now.timeIntervalSince(openedAt) < 12.26 {
            dlog("vlc", "brak obrazu po 12 s (stan: \(stateName(st)), dane w buforze: \(Hub.shared.bufferedSeconds.s1) s)")
        }
        if kind == .live && !pictureLogged && !directTried && now.timeIntervalSince(openedAt) > 5 && st != .playing && st != .buffering && Hub.shared.bufferedSeconds > 2 {
            directTried = true
            directPlay("VLC nie odtwarza z bufora (stan: \(stateName(st)))")
            return
        }
        // awaryjne odtwarzanie bezpośrednie też nie ruszyło (ani obrazu, ani dźwięku przez 15 s) – plansza i ponawianie
        if kind == .live, directFallback, !pictureLogged, noSignal == nil, t <= 0, now.timeIntervalSince(openedAt) > 15 { markDead("źródło nie odpowiada także przy połączeniu bezpośrednim") }
        if kind == .vod {
            let pos = Double(t) / 1000
            if abs(pos - stats.position) >= 0.5 { stats.position = pos }
            if let l = vlc.media?.length.intValue, l > 0, Double(l) / 1000 != duration { duration = Double(l) / 1000; stats.duration = duration }
            if !subsChecked, pictureLogged, now.timeIntervalSince(openedAt) > 5, st == .playing {
                subsChecked = true
                if Store.shared.settings.autoSubs { polishSubs(force: false) }
            }
            if vodResume > 5, duration > 0, t > 0 { vlc.time = VLCTime(int: Int32(vodResume * 1000)); vodResume = 0 }
            if pos > 1 { vodLastPos = pos }
            // koniec filmu tylko wtedy, gdy naprawdę jesteśmy przy końcu; inaczej to zerwane połączenie – wznawiamy od tego samego miejsca
            if now.timeIntervalSince(openedAt) > 1.5, st == .ended || st == .error || (st == .stopped && now.timeIntervalSince(openedAt) > 4) {
                let nearEnd = duration > 0 && vodLastPos > duration - 90
                if st == .ended && (nearEnd || (duration == 0 && vodLastPos > 0 && vodRetries >= 3)) {
                    saveSession()
                    if Store.shared.settings.autoNext, let n = nextEpisode {
                        dlog("odtwarzacz", "koniec odcinka – włączam następny: S\(n.season)E\(n.num)")
                        playEpisode(n); return
                    }
                    stop(); return
                }
                if vodRetries < 3, let u = vodURL {
                    vodRetries += 1
                    dlog("odtwarzacz", "film przerwany (\(stateName(st))) w \(Int(vodLastPos)) s z \(Int(duration)) s – ponowne otwarcie (próba \(vodRetries))")
                    flash("Połączenie z filmem zostało przerwane – wznawiam…", 4)
                    vodResume = max(0, vodLastPos - 3)
                    vlc.stop()
                    openVOD(u)
                } else {
                    dlog("odtwarzacz", "film przerwany (\(stateName(st))) – nie udało się wznowić")
                    saveSession(); stop()
                }
                return
            }
            if st == .playing, pictureLogged, now.timeIntervalSince(openedAt) > 60 { vodRetries = 0 }
            return
        }
        // --- zacięcia: czas obrazu nie idzie do przodu, a nie jest pauza ---
        if t != lastT && t > 0 {
            if lastT > 0, stallStart == nil, st != .paused { let d = now.timeIntervalSince(lastMove); if d >= 0.7 && d < 1.6 { microStall(d, now) } }
            lastT = t; lastMove = now
            if let s = stallStart {
                let d = now.timeIntervalSince(s) + 0.5
                if d >= 1.5, kind == .live { vlcLagExtra += d; vlcCatchAt = now }
                endStall(d)
            }
            if starting, kind == .live, now.timeIntervalSince(openedAt) > 3 { starting = false; noSignal = nil }   // sam dźwięk (radio)
        } else if !paused && st != .paused && lastT > 0 && stallStart == nil && now.timeIntervalSince(lastMove) > 1.5 {
            stallStart = lastMove
        }
        // Szybkie wznowienie: VLC stoi, choć od dostawcy znów płyną dane i czeka na niego co najmniej 3 s nieodebranego
        // obrazu (raport 3.14.0: stał 11,5 s, mając 15 s). Otwieramy go ponownie od razu.
        if kind == .live, !directFallback, !paused, let s = stallStart, now.timeIntervalSince(s) > 3, Hub.shared.cushion >= 3,
           (source?.recentGap(within: 2) ?? 0) < 1.5, now.timeIntervalSince(resumeAt) > 10, now.timeIntervalSince(openedAt) > 5 {
            resumeAt = now
            let have = Hub.shared.bufferedSeconds, d = now.timeIntervalSince(s)
            dlog("odtwarzacz", "VLC stoi \(d.s1) s, a czeka na niego \(Hub.shared.cushion.s1) s obrazu – otwieram od razu przy zapasie \(min(target, have).s1) s")
            endStall(d)
            openVLC(back: mode == .stable ? -1 : min(target, have)); pictureLogged = true
            return
        }
        if (st == .error || st == .ended || st == .stopped), pictureLogged, now.timeIntervalSince(vlcReopenAt) > 3, now.timeIntervalSince(openedAt) > 3 {
            vlcReopenAt = now
            dlog("odtwarzacz", "VLC przerwał odtwarzanie (\(stateName(st))) – ponowne otwarcie")
            vlcFailedHere("VLC przerwał odtwarzanie")
            if directFallback, let lu = liveURL() {
                vlc.media = VLCMedia(url: lu); vlc.play(); openedAt = now
            } else { openVLC(back: min(max(target, 2), Hub.shared.bufferedSeconds)); pictureLogged = true }
        }
        // --- zamrożony obraz przy grającym dźwięku: czas idzie, a VLC nie wyświetla nowych klatek ---
        if kind == .live, st == .playing, !paused, pictureLogged {
            if freezeCh != channel?.id { freezeCh = channel?.id; freezeCount = 0; picCount = 0; picAt = now }
            let shown = Int(vlc.media?.statistics.displayedPictures ?? 0)
            if shown != picCount { picCount = shown; picAt = now }
            else if picCount > 0, now.timeIntervalSince(picAt) > 4, now.timeIntervalSince(openedAt) > 8, now.timeIntervalSince(lastMove) < 1 {
                freezeCount += 1; picAt = now; picCount = 0
                let pref = enginePref
                if freezeCount >= 2, pref != "vlc", HLS.shared.avCompatible == true, HLS.shared.noIDR != true, !directFallback, let id = channel?.id {
                    dlog("odtwarzacz", "VLC: obraz znów zamrożony przy grającym dźwięku – przełączam ten kanał na odtwarzacz Apple")
                    vlcOnly.remove(id); vlc.stop(); vlcOpened = false; useAV = true; openAV()
                    return
                } else if freezeCount <= 4 {
                    dlog("odtwarzacz", "VLC: obraz zamrożony przy grającym dźwięku (klatki stoją od 4 s) – ponowne otwarcie obrazu")
                    if directFallback, let lu = liveURL() { vlc.media = VLCMedia(url: lu); vlc.play(); openedAt = now }
                    else { openVLC(back: min(max(target, 2), Hub.shared.bufferedSeconds)) }
                    return
                }
            }
        }
        // --- zapas: dobieranie (wolniej) i nadrabianie (szybciej) ---
        let c = Hub.shared.cushion + vlcCacheS
        cushionNow = c
        if abs(c - stats.cushion) >= 0.5 { stats.cushion = c }
        realNow = nil
        // VLC po zacięciu wznawia od miejsca, w którym stanął – każde zacięcie zostawało jako dodatkowe opóźnienie do końca
        // oglądania. Sekundę po zacięciu (obraz i tak dopiero co ruszył) otwieramy go raz jeszcze przy docelowym zapasie.
        // Tylko gdy uzbierało się co najmniej 5 s i nie częściej niż raz na 2 minuty; nie w trybie stabilnym i nie po pauzie.
        if kind == .live, let t = trimAt, now.timeIntervalSince(t) >= 1 {
            trimAt = nil
            let have = Hub.shared.bufferedSeconds
            if mode != .stable, !timeshift, !directFallback, !paused, vlcBack + vlcLagExtra - target >= 3, have >= 2 {
                dlog("odtwarzacz", "VLC, mniejszy zapas: otwieram ponownie przy \(min(target, have).s1) s (było ok. \((vlcBack + vlcLagExtra).s1) s)")
                openVLC(back: min(target, have)); pictureLogged = true
                return
            }
        }
        if kind == .live, let t0 = vlcCatchAt, now.timeIntervalSince(t0) >= 1.0 {
            vlcCatchAt = nil
            let have = Hub.shared.bufferedSeconds
            if mode != .stable, !timeshift, !directFallback, !paused, vlcLagExtra >= 5, have >= 2, now.timeIntervalSince(vlcCatchLast) > 120 {
                vlcCatchLast = now
                dlog("odtwarzacz", "VLC po zacięciu: szacowane dodatkowe opóźnienie \(vlcLagExtra.s1) s – otwieram ponownie przy zapasie \(min(target, have).s1) s")
                openVLC(back: min(target, have)); pictureLogged = true
                return
            }
        }
        // VLC: bez zmian tempa – zmiana tempa na żywo powodowała w VLC gubienie klatek
        if kind == .live, now.timeIntervalSince(avLogAt) >= 15 {
            avLogAt = now
            if let m = vlc.media {
                let v = m.statistics
                dlog("vlc", "zapas \(c.s1) s, wyświetlone klatki \(v.displayedPictures), zgubione klatki \(v.lostPictures), zgubione porcje dźwięku \(v.lostAudioBuffers)")
            }
        }
    }

    private func endStall(_ dur: Double) {
        guard let s = stallStart else { return }
        stallStart = nil; setStalled(false)
        if dur < 1.5 { return }
        SourceStats.shared.stall(qKey, srcName, srcAcct, dur)
        healthySince = Date(); cleanSince = Date()   // chwilowy przestój odtwarzacza, niewidoczny dla widza – nie liczymy jako zacięcie
        let gap = source?.recentGap(within: dur + 6) ?? 0
        let prov = gap >= 1.2
        let why = prov ? "dostawca (przerwa w dostawie danych \(gap.s1) s)" : "odtwarzacz lub sieć (dane od dostawcy płynęły)"
        stalls.append((s, dur, prov, why))
        if !prov, !useAV { vlcFailedHere("zacięcie \(dur.s1) s przy płynących danych") }
        Store.shared.qAdd(qKey, stall: true, provider: prov)
        dlog("odtwarzacz", "zacięcie \(dur.s1) s – przyczyna: \(why); zapas był \(cushionNow.s1) s" + (useAV ? " (rzeczywisty \(realNow.map { "\($0.s1) s" } ?? "?"))" : ""))
        if prov {
            gapRemember(gap)
            let extra = (Store.shared.latExtra[chKey] ?? 0)
            Store.shared.latExtra[chKey] = min(28, max(extra, gap + 1.5 - mode.base))
            dlog("odtwarzacz", "zapas docelowy na tym kanale: \(target.s1) s (pamiętany przez 3 h)")
        }
        // automatyczne zapasowe źródło: 3 zacięcia z winy dostawcy w 3 minuty
        let recent = stalls.filter { $0.prov && Date().timeIntervalSince($0.at) < 180 }
        // także: dwa długie zacięcia (razem co najmniej 12 s) – nie czekamy na trzecie
        let long = recent.count >= 2 && recent.reduce(0) { $0 + $1.dur } >= 12
        if Store.shared.settings.autoAlt, recent.count >= 3 || long, !alts.isEmpty, Date().timeIntervalSince(lastAltSwitch) > 120,
           alts.contains(where: { canTry($0) }) {
            switchAlt(auto: true)
        }
    }

    private func stateName(_ s: VLCMediaPlayerState) -> String {
        switch s {
        case .stopped: return "zatrzymany"
        case .opening: return "otwieranie"
        case .buffering: return "buforowanie"
        case .ended: return "koniec"
        case .error: return "błąd"
        case .playing: return "odtwarzanie"
        case .paused: return "pauza"
        default: return "inny (\(s.rawValue))"
        }
    }

    // MARK: EPG
    private func loadEpg() {
        epgTask?.cancel()
        guard let ch = channel, let api = api else { return }
        let prof = epgProfile
        // zanim przyjdzie pełny program: audycja „teraz” zapamiętana przy liście kanałów – pasek nie zaczyna od pustego
        if prof == nil {
            Task { [weak self] in
                guard let e = await NowEpg.shared.cached(ch.id) else { return }
                await MainActor.run { [weak self] in if let s = self, s.channel?.id == ch.id, s.epg.isEmpty { s.epg = [e] } }
            }
        }
        epgTask = Task { [weak self] in
            while !Task.isCancelled {
                _ = api
                let e = await EpgService.epg(for: ch, limit: 8, allowDownload: true, profile: prof)
                await MainActor.run { [weak self] in if self?.channel?.id == ch.id { self?.epg = e; self?.epgLoaded = true } }
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            }
        }
    }

    // MARK: raport (strona w sieci domowej)
    func report() -> String {
        var r = "BynioTV dla Apple TV \(appVersion) (budowanie \(appBuild))\n"
        r += "Utworzono: \(Date())\n"
        let s = Store.shared.settings
        r += "Ustawienia: opóźnienie=\(s.latency.rawValue), przeplot=\(s.deinterlace), zapasowe źródła=\(s.autoAlt)\n"
        if kind == .live, let ch = channel {
            r += "Odtwarzacz: \(engineName). \(HLS.shared.describe)\n"
            r += "Kanał: \(ch.name) (id \(ch.id)), zapas docelowy \(target.s1) s, zapas teraz \(cushionNow.s1) s" + (useAV ? " (rzeczywisty \(realNow.map { "\($0.s1) s" } ?? "?"))" : "") + ", tempo \(rateNow)\n"
            r += "Obraz: \(Int(videoSize.width))x\(Int(videoSize.height)), przepływność ok. \(Int(Hub.shared.rate * 8 / 1000)) kb/s\n"
            let gi = HLS.shared.gopInfo
            if !gi.isEmpty { r += "Strumień: \(gi)\n" }
            r += "Ekran: \(UIScreen.main.maximumFramesPerSecond) Hz, obraz \(stats.fps) kl/s\(HLS.shared.isInterlaced == true ? " z przeplotem" : "")\(dispNote.isEmpty ? "" : " – " + dispNote)\n"
            r += "Zacięcia w tej sesji: \(stalls.count), krótkie przycięcia (0,5–1,5 s): \(microN)\n"
            if !flowHist.isEmpty {
                let low = flowHist.filter { $0 < 90 }.count
                r += "Napływ obrazu (okna 15 s): \(flowHist.count) pomiarów, najmniej \(flowHist.min() ?? 0)%, poniżej 90%: \(low)\n"
            }
            for x in stalls { r += "  \(x.at): \(x.dur.s1) s – \(x.why)\n" }
        }
        if !starts.isEmpty {
            let sorted = starts.map { $0.total }.sorted()
            r += "Start kanałów (ostatnie \(starts.count)): mediana \(sorted[sorted.count / 2].s1) s, najdłuższy \(sorted[sorted.count - 1].s1) s\n"
            for x in starts.suffix(8) { r += "  „\(x.name)”: \(x.text)\n" }
        }
        r += SourceStats.shared.report
        r += LogoStore.shared.report + EpgStats.shared.report
        r += "\n--- dziennik ---\n" + Log.shared.text()
        if !Log.shared.previous.isEmpty { r += "\n\n--- poprzednie uruchomienie aplikacji (koniec dziennika) ---\n" + Log.shared.previous }
        return r
    }
}

#if !os(macOS)
/// Widok z obrazem VLC.
struct VLCView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        PlayerModel.shared.attach(v)
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        let vv = PlayerModel.shared.videoView
        if vv.superview !== uiView { PlayerModel.shared.attach(uiView) }
        vv.frame = uiView.bounds
        PlayerModel.shared.avView.frame = uiView.bounds
    }
}
#endif

/// Pomiary źródeł z ostatnich dni (jak grało każde źródło: zacięcia, niedomaganie dostawcy, przerwy w dostawie, start).
/// Na razie tylko zbierane i pokazywane w raporcie – na ich podstawie można później zaczynać od źródła, które gra najrówniej.
final class SourceStats {
    private let lock = NSLock()
    static let shared = SourceStats()
    struct E: Codable { var name: String; var acct: String; var min = 0.0; var stalls = 0; var stallSec = 0.0; var win = 0; var low = 0; var maxGap = 0.0; var starts = 0; var startSum = 0.0; var at = 0.0; var micro: Int? = nil }
    private var d: [String: E] = (try? JSONDecoder().decode([String: E].self, from: UserDefaults.standard.data(forKey: "srcStats") ?? Data())) ?? [:]
    private var savedAt = Date()
    private func touch(_ k: String, _ name: String, _ acct: String, _ f: (inout E) -> Void) {
        lock.lock()
        var e = d[k] ?? E(name: name, acct: acct)
        e.name = name; e.acct = acct; e.at = Date().timeIntervalSince1970
        f(&e); d[k] = e
        let due = Date().timeIntervalSince(savedAt) > 120
        lock.unlock()
        if due { save() }
    }
    func window(_ k: String, _ name: String, _ acct: String, minutes: Double, pct: Int, gap: Double) {
        touch(k, name, acct) { $0.min += minutes; $0.win += 1; if pct < 85 { $0.low += 1 }; $0.maxGap = max($0.maxGap, gap) }
    }
    func stall(_ k: String, _ name: String, _ acct: String, _ dur: Double) { touch(k, name, acct) { $0.stalls += 1; $0.stallSec += dur } }
    func micro(_ k: String, _ name: String, _ acct: String) { touch(k, name, acct) { $0.micro = ($0.micro ?? 0) + 1 } }
    /// Ocena źródła z pomiarów: minuty oglądania i „dokuczliwość” na godzinę (sekundy zacięć + krótkie przycięcia + niedomaganie dostawcy).
    func score(_ k: String) -> (min: Double, bad: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard let e = d[k], e.min >= 1 else { return nil }
        let h = e.min / 60
        return (e.min, (e.stallSec + 0.7 * Double(e.micro ?? 0)) / h + (e.win > 0 ? Double(e.low * 100 / e.win) : 0) * 0.5)
    }
    func start(_ k: String, _ name: String, _ acct: String, _ secs: Double) { touch(k, name, acct) { $0.starts += 1; $0.startSum += secs } }
    func save() {
        lock.lock()
        savedAt = Date()
        let old = Date().timeIntervalSince1970 - 7 * 86400
        d = d.filter { $0.value.at > old }
        let snap = d
        lock.unlock()
        if let data = try? JSONEncoder().encode(snap) { UserDefaults.standard.set(data, forKey: "srcStats") }
    }
    var report: String {
        lock.lock(); let all = d; lock.unlock()
        let top = all.values.filter { $0.min >= 3 }.sorted { $0.min > $1.min }.prefix(14)
        guard !top.isEmpty else { return "" }
        var r = "Źródła – pomiary z ostatnich 7 dni (min. 3 min oglądania):\n"
        for e in top {
            let perH = Double(e.stalls) / max(e.min / 60, 0.05)
            r += String(format: "  „%@” · konto „%@”: %.0f min, zacięć %.1f/h (%.0f s), krótkich przycięć \(e.micro ?? 0), dostawca nie nadążał w %d%% pomiarów, największa przerwa w dostawie %.0f s, start średnio %.1f s\n",
                        e.name, e.acct, e.min, perH, e.stallSec, e.win > 0 ? e.low * 100 / e.win : 0, e.maxGap, e.starts > 0 ? e.startSum / Double(e.starts) : 0)
        }
        return r
    }
}
