import Foundation

/// Filtr strumienia TS od dostawcy (wydzielony z LiveSource, żeby dało się go sprawdzać testem w CI):
/// – składa pełne pakiety po 188 bajtów (synchronizacja na bajtach 0x47),
/// – po ponownym połączeniu pomija pakiety, które już przyszły (porównanie skrótów pakietów),
/// – pomija powtórkę starszego obrazu w innym „opakowaniu” (pilnowanie czasu obrazu PTS).
/// Bez wątków i bez zależności od aplikacji – wszystko dzieje się w kolejce LiveSource.
final class TSFilter {
    /// po ponownym połączeniu bez wspólnego fragmentu albo przy skoku czasu – następny odcinek dostaje znacznik nieciągłości
    var onDiscontinuity: (() -> Void)?

    private var carry = Data()
    private var synced = false
    private var ring = [UInt64](repeating: 0, count: 200_000)
    private var ringPos = 0
    private var ringSet: [UInt64: Int] = [:]
    private var skipping = false
    private var matched = 0, pre = 0, misses = 0
    private var pending = Data()
    private var skippedPk = 0
    private var olderSeen = false, olderPk = 0
    // Ochrona przed powtórką po ponownym połączeniu: część serwerów wysyła wtedy jeszcze raz ostatnie kilkadziesiąt sekund
    // w innym „opakowaniu” (inne bajty, ten sam obraz) – porównanie pakietów tego nie wykrywa, więc pilnujemy czasu obrazu.
    private var maxPts: Int64 = -1
    private var gatePts: Int64 = -1
    private var gateArmed = false
    private var gateDropping = false
    private var gateDropped = 0

    /// Nowe połączenie z serwerem (nie pierwsze): od teraz szukamy miejsca, w którym nowe dane łączą się z poprzednimi.
    func reconnected() {
        gateArmed = maxPts >= 0; gatePts = maxPts; gateDropping = false; gateDropped = 0
        skipping = true; matched = 0; pre = 0; misses = 0; pending.removeAll(); synced = false; carry.removeAll(); skippedPk = 0; olderSeen = false; olderPk = 0
    }

    private func hash(_ p: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in p { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }
    private func remember(_ h: UInt64) {
        let old = ring[ringPos]
        if old != 0, let c = ringSet[old] { if c <= 1 { ringSet.removeValue(forKey: old) } else { ringSet[old] = c - 1 } }
        ring[ringPos] = h; ringSet[h, default: 0] += 1
        ringPos = (ringPos + 1) % ring.count
    }

    /// Czas obrazu (PTS) z pakietu zaczynającego klatkę obrazu (PES strumienia 0xE0–0xEF), inaczej nil.
    static func videoPTS(_ p: UnsafeRawBufferPointer) -> Int64? {
        guard p.count == 188, p[1] & 0x40 != 0 else { return nil }
        let afc = Int(p[3] >> 4) & 3
        var off = 4
        if afc & 2 != 0 { off = 5 + Int(p[4]) }
        guard afc & 1 != 0, off + 14 < 188, p[off] == 0, p[off + 1] == 0, p[off + 2] == 1, p[off + 3] & 0xF0 == 0xE0, p[off + 7] & 0x80 != 0 else { return nil }
        return (Int64(p[off + 9] >> 1) & 7) << 30 | Int64(p[off + 10]) << 22 | Int64(p[off + 11] >> 1) << 15 | Int64(p[off + 12]) << 7 | Int64(p[off + 13] >> 1)
    }
    /// pakiet z flagą „punkt wejścia” (random access) w polu adaptacji – początek klatki kluczowej
    static func isKey(_ p: UnsafeRawBufferPointer) -> Bool { Int(p[3] >> 4) & 2 != 0 && p[4] > 0 && p[5] & 0x40 != 0 }
    /// PAT, pusty pakiet albo początek tablicy PMT (table_id 2)
    static func isTable(_ p: UnsafeRawBufferPointer, pid: Int) -> Bool {
        if pid == 0 || pid == 0x1FFF { return true }
        guard p[1] & 0x40 != 0 else { return false }
        let afc = Int(p[3] >> 4) & 3
        guard afc & 1 != 0 else { return false }
        var off = 4
        if afc & 2 != 0 { off = 5 + Int(p[4]) }
        guard off < 187 else { return false }
        let t = off + 1 + Int(p[off])
        return t < 188 && p[t] == 0x02 && !(p[off] == 0 && p[off + 1] == 0 && off + 2 < 188 && p[off + 2] == 1)
    }
    /// różnica czasów obrazu a − b w sekundach (z przejściem licznika 33-bitowego)
    static func secs(_ a: Int64, _ b: Int64) -> Double {
        var d = a - b
        if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
        return Double(d) / 90000
    }

    /// Przyjmuje porcję danych z sieci, zwraca pakiety do dalszego przetwarzania (pełne, bez powtórek).
    /// `rate` – przepływność kanału (bajty/s), tylko do opisów w dzienniku.
    func process(_ data: Data, rate: Double) -> Data {
        carry.append(data)
        if !synced {
            // szukamy trzech kolejnych bajtów synchronizacji 0x47 co 188 bajtów
            var found = -1
            carry.withUnsafeBytes { b in
                let n = b.count
                var i = 0
                while i + 376 < n {
                    if b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47 { found = i; break }
                    i += 1
                }
            }
            if found < 0 { if carry.count > 1_000_000 { carry = Data(carry.suffix(400)) }; return Data() }
            if found > 0 { carry = Data(carry.dropFirst(found)) }
            synced = true
        }
        let n = carry.count / 188 * 188
        guard n > 0 else { return Data() }
        var out = Data(capacity: n)
        carry.withUnsafeBytes { all in
            var i = 0
            while i < n {
                let p = UnsafeRawBufferPointer(rebasing: all[i..<(i + 188)])
                i += 188
                if p[0] != 0x47 { synced = false; continue }
                let pid = (Int(p[1] & 0x1F) << 8) | Int(p[2])
                let h = hash(p)
                if skipping {
                    // tabele strumienia (PAT/PMT) i pakiety puste powtarzają się co chwilę bajt w bajt – nie mówią nic o tym,
                    // czy serwer powtarza obraz; wcześniej taki pakiet po pierwszym nowym kasował zebrane już nowe pakiety
                    if TSFilter.isTable(p, pid: pid) { continue }
                    if ringSet[h] != nil { matched += 1; misses = 0; pending.removeAll(); skippedPk += 1; continue }
                    if matched == 0 {
                        if gateArmed, let t = TSFilter.videoPTS(p) {
                            // Żaden pakiet nie powtórzył się bajt w bajt, a przyszła klatka obrazu: rozstrzyga jej czas.
                            // Wcześniej czekaliśmy tu na 150 tys. pakietów (ok. 28 MB) i gubiliśmy cały ten czas nowy obraz.
                            let sec = TSFilter.secs(t, gatePts)
                            if sec < -240 || sec > 60 || (!olderSeen && sec > -1) {
                                // nowy obraz od razu (albo skok czasu – nowy koder): dalej zwykła kontrola czasu obrazu niżej
                                skipping = false
                                if sec > -1 && sec <= 60 { dlog("źródło", "po ponownym połączeniu serwer nadaje od razu nowy obraz – bez powtórki") }
                            } else if sec > 0 && (TSFilter.isKey(p) || sec > 2) {
                                // koniec powtórki starszego obrazu w innym „opakowaniu” – od klatki kluczowej obraz jest już nowy
                                skipping = false; gateArmed = false
                                dlog("źródło", "po ponownym połączeniu serwer powtórzył starszy obraz – pominięto \((Double(olderPk * 188) / max(rate, 1)).s1) s powtórki")
                            } else {
                                // starszy obraz: pomijamy, ale nadal porównujemy pakiety – gdy powtórka dojdzie do miejsca,
                                // które już mamy bajt w bajt, połączenie będzie bezszwowe
                                olderSeen = true; olderPk += 1; continue
                            }
                        } else {
                            if olderSeen { olderPk += 1 }
                            pre += 1
                            // bez obrazu (radio) albo przed pierwszą klatką: limit ok. 3 s danych zamiast 150 tys. pakietów
                            let limit = gateArmed ? 150_000 : max(1000, Int(rate * 3 / 188))
                            if pre > limit { skipping = false; onDiscontinuity?(); dlog("źródło", "po ponownym połączeniu brak wspólnego fragmentu – kontynuacja") }
                            else { continue }
                        }
                    } else {
                        misses += 1
                        pending.append(contentsOf: p)
                        if misses < 3 { continue }
                        skipping = false
                        dlog("źródło", "po ponownym połączeniu pominięto \(skippedPk) powtórzonych pakietów (\((Double(skippedPk * 188) / max(rate, 1)).s1) s obrazu)")
                        out.append(pending); pending.removeAll()
                        continue
                    }
                }
                // czas obrazu z nagłówka PES (pakiet zaczynający klatkę obrazu)
                if p[1] & 0x40 != 0 {
                    let afc = Int(p[3] >> 4) & 3
                    var off = 4
                    if afc & 2 != 0 { off = 5 + Int(p[4]) }
                    if afc & 1 != 0, off + 14 < 188, p[off] == 0, p[off + 1] == 0, p[off + 2] == 1, p[off + 3] & 0xF0 == 0xE0, p[off + 7] & 0x80 != 0 {
                        let pts = (Int64(p[off + 9] >> 1) & 7) << 30 | Int64(p[off + 10]) << 22 | Int64(p[off + 11] >> 1) << 15 | Int64(p[off + 12]) << 7 | Int64(p[off + 13] >> 1)
                        if gateArmed {
                            var d = pts - gatePts
                            if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            let sec = Double(d) / 90000
                            if !gateDropping {
                                if sec <= -1.0 && sec > -240 { gateDropping = true }                 // serwer zaczął od starszego obrazu
                                else { gateArmed = false; if sec < -240 || sec > 60 { onDiscontinuity?() } }
                            }
                            if gateDropping {
                                let rai = afc & 2 != 0 && p[4] > 0 && p[5] & 0x40 != 0
                                if sec > 0 && (rai || sec > 2) {
                                    gateArmed = false; gateDropping = false
                                    dlog("źródło", "po ponownym połączeniu serwer powtórzył starszy obraz – pominięto \((Double(gateDropped * 188) / max(rate, 1)).s1) s powtórki")
                                }
                            }
                        }
                        if !gateDropping {
                            var d = pts - maxPts
                            if d > Int64(1) << 32 { d -= Int64(1) << 33 } else if d < -(Int64(1) << 32) { d += Int64(1) << 33 }
                            if maxPts < 0 || d > 0 || d < -Int64(90000 * 30) { maxPts = pts }
                        }
                    }
                }
                if gateDropping { gateDropped += 1; continue }
                remember(h)
                out.append(contentsOf: p)
            }
        }
        // Reszta po pełnych pakietach (< 188 bajtów) jako NOWE, zwarte dane. Wcześniej było tu carry.removeFirst(n):
        // na typie Data to tylko przesuwa początek, a cała dotychczasowa pamięć zostaje – przy długim oglądaniu jednego
        // kanału bufor rósł o przepływność kanału (zmierzone ok. 45 MB na minutę, do 1,8 GB).
        carry = (synced && n < carry.count) ? Data(carry.dropFirst(n)) : Data()
        return out
    }
}
