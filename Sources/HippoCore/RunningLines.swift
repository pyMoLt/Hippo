import Foundation

/// Header and footer that repeat from page to page.
public enum RunningLines {
    /// Lines at the top and bottom of a page that may belong to the header or footer.
    private static let edge = 3

    /// "12 Kapitel 3" and "13 Kapitel 3" are the same line.
    private static func key(_ line: some StringProtocol) -> String {
        String(line.lowercased().filter { $0.isLetter })
    }

    private static func edgeKeys(_ page: String) -> Set<String> {
        let lines = page.split(whereSeparator: \.isNewline).filter { $0.contains { !$0.isWhitespace } }
        return Set((lines.prefix(edge) + lines.suffix(edge)).map(key).filter { $0.count >= 3 })
    }

    /// "9. SEMESTER › PÄDIATRIE/NEUGEBORENE": the path of a page, printed in capitals above its title.
    private static func isPath(_ line: String) -> Bool {
        line.filter(\.isLetter).count >= 12 && line == line.uppercased() && line.contains { "›»/>|".contains($0) }
    }

    /// Replaces lines at the edge of `page` that stand at the edge of at least two neighbours, and printed paths, by line breaks of the same length.
    public static func blanked(_ page: String, neighbours: [String]) -> String {
        var counts: [String: Int] = [:]
        for neighbour in neighbours { for key in edgeKeys(neighbour) { counts[key, default: 0] += 1 } }
        let running = Set(counts.filter { $0.value >= 2 }.keys)
        let result = NSMutableString(string: page)
        var lines: [NSRange] = []
        (page as NSString).enumerateSubstrings(in: NSRange(location: 0, length: result.length), options: .byLines) { text, range, _, _ in
            if let text, text.contains(where: { !$0.isWhitespace }) { lines.append(range) }
        }
        for range in Set(lines.prefix(edge) + lines.suffix(edge)) {
            let line = (page as NSString).substring(with: range)
            guard running.contains(key(line)) || isPath(line) else { continue }
            result.replaceCharacters(in: range, with: String(repeating: "\n", count: range.length))
        }
        return result as String
    }
}
