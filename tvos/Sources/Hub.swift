import Foundation

// MARK: - Hub: bufor ostatnich danych kanału (odtwarzacz czyta go przez lokalny serwer)

/// Trzyma ostatnie ~48 MB strumienia na żywo. Odtwarzacz (VLC) czyta z niego przez http://127.0.0.1,
/// więc po zmianie zapasu można go uruchomić ponownie od dowolnego miejsca bez utraty obrazu.
final class Hub {
    static let shared = Hub()
    private let lock = NSLock()
    private var chunks: [(off: Int64, data: Data)] = []
    private(set) var start: Int64 = 0
    private(set) var end: Int64 = 0
    private(set) var gen = 0
    /// do którego miejsca odtwarzacz już pobrał dane – reszta to zapas czekający w buforze
    private(set) var readOff: Int64 = 0
    private var waiters: [() -> Void] = []
    private let cap: Int64 = 48 << 20
    /// szacowana przepływność strumienia (bajty/s) – do zamiany sekund zapasu na bajty
    private(set) var rate: Double = 1_000_000
    private var rateBytes: Int64 = 0
    private var rateAt = Date()

    /// indeks pierwszego ważnego fragmentu – stare fragmenty nie są usuwane z początku tablicy przy każdej porcji
    /// (to przesuwało całą tablicę), tylko co jakiś czas hurtem
    private var head = 0

    func reset() -> Int {
        lock.lock()
        chunks.removeAll(); head = 0; start = 0; end = 0; readOff = 0; gen += 1; rateBytes = 0; rateAt = Date(); rate = 1_000_000
        let w = waiters; waiters.removeAll()
        let g = gen
        lock.unlock()
        w.forEach { $0() }
        return g
    }

    func append(_ d: Data, gen g: Int) {
        guard !d.isEmpty else { return }
        lock.lock()
        guard g == gen else { lock.unlock(); return }
        chunks.append((end, d)); end += Int64(d.count); rateBytes += Int64(d.count)
        while end - start > cap, chunks.count - head > 1 { chunks[head].data = Data(); head += 1; start = chunks[head].off }
        if head >= 512 && head * 2 >= chunks.count { chunks.removeFirst(head); head = 0 }
        let w = waiters; waiters.removeAll()
        lock.unlock()
        w.forEach { $0() }
    }

    /// Aktualizacja szacunku przepływności (wywoływana co kilka sekund, tylko gdy dane płyną w tempie na żywo).
    func sampleRate(realtime: Bool) {
        lock.lock(); defer { lock.unlock() }
        let dt = Date().timeIntervalSince(rateAt)
        guard dt >= 4 else { return }
        if realtime && rateBytes > 0 { rate = rate * 0.7 + (Double(rateBytes) / dt) * 0.3 }
        rateBytes = 0; rateAt = Date()
    }

    /// indeks fragmentu zawierającego bajt `o` (wyszukiwanie binarne; wymaga start <= o < end, pod blokadą)
    private func chunkIndex(_ o: Int64) -> Int {
        var lo = head, hi = chunks.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if chunks[mid].off <= o { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func read(from off: Int64, max: Int, gen g: Int) -> (Data?, Int64, Bool) {
        lock.lock(); defer { lock.unlock() }
        if g != gen { return (nil, off, true) }
        var o = off < start ? start : off
        if o >= end || chunks.count <= head { return (nil, o, false) }
        var out = Data()
        var i = chunkIndex(o)
        while i < chunks.count && out.count < max {
            let c = chunks[i]
            let s = Int(o - c.off)
            let n = Swift.min(c.data.count - s, max - out.count)
            if n > 0 { out.append(c.data.subdata(in: s..<(s + n))); o += Int64(n) }
            i += 1
        }
        readOff = o
        return (out, o, false)
    }
    /// zapas w sekundach: dane w buforze, których odtwarzacz jeszcze nie pobrał
    var cushion: Double { lock.lock(); defer { lock.unlock() }; return Double(Swift.max(0, end - readOff)) / rate }
    var hasData: Bool { lock.lock(); defer { lock.unlock() }; return end > 0 }

    func wait(_ f: @escaping () -> Void) { lock.lock(); waiters.append(f); lock.unlock() }

    func offset(backSeconds: Double) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        if backSeconds < 0 { return start }
        return Swift.max(start, end - Int64(backSeconds * rate))
    }

    func tail(_ bytes: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        var out = Data()
        let from = Swift.max(start, end - Int64(bytes))
        guard from < end, chunks.count > head else { return out }
        for i in chunkIndex(from)..<chunks.count {
            let c = chunks[i]
            let s = Swift.max(0, Int(from - c.off))
            if s < c.data.count { out.append(c.data.subdata(in: s..<c.data.count)) }
        }
        return out
    }
    var bufferedSeconds: Double { lock.lock(); defer { lock.unlock() }; return Double(end - start) / rate }
    var heldMB: Double { lock.lock(); defer { lock.unlock() }; return Double(end - start) / 1_048_576 }
}
