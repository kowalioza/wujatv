import Foundation

/// Dziennik programu (w pamięci, ostatnie ~4000 wierszy). Loginy i hasła w adresach są maskowane.
final class Log {
    static let shared = Log()
    private let q = DispatchQueue(label: "wujatv.log")
    private var lines: [String] = []
    private var unsaved = 0
    private var saveQueued = false
    /// koniec dziennika z poprzedniego uruchomienia (raport nie traci informacji po ponownym uruchomieniu aplikacji)
    let previous: String
    private static var file: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("dziennik.txt") }

    init() {
        let old = (try? String(contentsOf: Log.file, encoding: .utf8)) ?? ""
        previous = old.split(separator: "\n", omittingEmptySubsequences: false).suffix(600).joined(separator: "\n")
        try? "".write(to: Log.file, atomically: true, encoding: .utf8)
    }

    /// zapis na dysk najwyżej co 3 s (i od razu przy wyjściu z aplikacji)
    private func scheduleSave() {
        if saveQueued { return }
        saveQueued = true
        q.asyncAfter(deadline: .now() + 3) { self.saveNow() }
    }
    private func saveNow() {
        saveQueued = false
        let tail = lines.suffix(1500).joined(separator: "\n")
        try? tail.write(to: Log.file, atomically: true, encoding: .utf8)
    }
    func flush() { q.sync { saveNow() } }
    private let df: DateFormatter = {
        let d = DateFormatter()
        d.dateFormat = "HH:mm:ss.SSS"
        d.locale = Locale(identifier: "pl_PL")
        return d
    }()
    private static let reCred = try! NSRegularExpression(pattern: "(/(?:live|movie|series|timeshift)/)[^/\\s]+/[^/\\s]+/")
    private static let reQuery = try! NSRegularExpression(pattern: "((?:username|password)=)[^&\\s]+")

    func add(_ tag: String, _ text: String) {
        let line = "\(df.string(from: Date())) [\(tag)] \(Log.mask(text))"
        q.async {
            self.lines.append(line)
            if self.lines.count > 4000 { self.lines.removeFirst(1000) }
            self.scheduleSave()
        }
        #if DEBUG
        print(line)
        #endif
    }

    var sizeKB: Int { q.sync { lines.reduce(0) { $0 + $1.utf8.count } / 1024 } }
    func text() -> String { q.sync { lines.joined(separator: "\n") } }

    static func mask(_ s: String) -> String {
        let r = NSRange(s.startIndex..., in: s)
        var out = reCred.stringByReplacingMatches(in: s, range: r, withTemplate: "$1***/***/")
        let r2 = NSRange(out.startIndex..., in: out)
        out = reQuery.stringByReplacingMatches(in: out, range: r2, withTemplate: "$1***")
        return out
    }
}

func dlog(_ tag: String, _ text: String) { Log.shared.add(tag, text) }

extension Double {
    var s1: String { String(format: "%.1f", self) }
}
