import Foundation

/// Builds a file name from what's on the first page: the document's own date
/// (if one is found) and its most prominent line near the top.
enum Naming {
    static func suggestedName(from lines: [TextLine], scannedAt: Date) -> String {
        let date = documentDate(in: lines) ?? scannedAt
        let day = DateFormatter.fileDate.string(from: date)
        if let title = title(from: lines) { return "\(day) \(title)" }
        return "\(day) Scan"
    }

    static func timestampName(_ date: Date) -> String {
        DateFormatter.fileTimestamp.string(from: date) + " Scan"
    }

    static func documentDate(in lines: [TextLine]) -> Date? {
        // Reading order (top of the page first), so the letter's own date wins
        // over dates further down such as due or expiry dates.
        let ordered = lines.sorted { a, b in
            abs(a.box.midY - b.box.midY) > 0.01 ? a.box.midY > b.box.midY : a.box.minX < b.box.minX
        }
        let text = ordered.map { $0.text }.joined(separator: "\n")
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let cal = Calendar.current
        let now = Date()
        for m in det.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let d = m.date else { continue }
            let y = cal.component(.year, from: d)
            // Only accept dates written with a day, month and year on the page.
            let raw = Range(m.range, in: text).map { String(text[$0]) } ?? ""
            guard raw.range(of: "\\d{4}|\\d{1,2}[/.\\-]\\d{1,2}[/.\\-]\\d{2}", options: .regularExpression) != nil else { continue }
            if y >= 1990 && d <= now.addingTimeInterval(2 * 86400) { return d }   // never a future date
        }
        return nil
    }

    static func title(from lines: [TextLine]) -> String? {
        let candidates = lines.filter(isTitleCandidate)
        guard let best = candidates.max(by: ranksBelow) else { return nil }
        return clean(best.text)
    }

    private static func isTitleCandidate(_ line: TextLine) -> Bool {
        guard line.box.minY > 0.5 else { return false }            // top half of the page
        let n = line.text.count
        guard n >= 4, n <= 60 else { return false }
        let letters = line.text.filter { $0.isLetter }.count
        guard letters >= 4 else { return false }
        return line.text.range(of: "^[\\d\\s/.,:-]+$", options: .regularExpression) == nil
    }

    /// Taller text wins; for equal height the higher line wins.
    private static func ranksBelow(_ a: TextLine, _ b: TextLine) -> Bool {
        if a.box.height != b.box.height { return a.box.height < b.box.height }
        return a.box.minY < b.box.minY
    }

    static func clean(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: "[/\\\\:*?\"<>|\\n\\t]", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-_,"))
        if t.count > 60 { t = String(t.prefix(60)).trimmingCharacters(in: .whitespaces) }
        return t.isEmpty ? nil : t
    }

    /// `name.pdf` in `folder`, adding " (2)", " (3)"… if it exists.
    static func uniqueURL(folder: URL, name: String) -> URL {
        var url = folder.appendingPathComponent(name + ".pdf")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) (\(n)).pdf")
            n += 1
        }
        return url
    }
}

extension DateFormatter {
    static let fileDate: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let fileTimestamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f
    }()
}
