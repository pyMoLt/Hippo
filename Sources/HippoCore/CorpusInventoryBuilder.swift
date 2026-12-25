import Accelerate
import Foundation

/// Builds the topic map of a whole subject without a language model: what there is, how long it takes, and which
/// documents from different folders deal with the same topic. Long books take part chapter by chapter.
public enum CorpusInventoryBuilder {
    /// A book is divided from this length on, when it has a usable table of contents.
    static let bookPages = 120
    /// Similarity of two groups (0…1, folder and title included) from which they are one topic.
    static let mergeThreshold: Float = 0.40
    /// A document without a group joins the nearest one from this similarity on.
    static let attachThreshold: Float = 0.24
    static let maximumUnits = 9
    static let maximumMinutes = 260

    public static func build(db: HippoDatabase, documents: [LibraryDocument], progress: [String: DocumentProgress] = [:]) throws -> CorpusInventory {
        let started = DispatchTime.now()
        let documents = documents.sorted { $0.filePath.localizedStandardCompare($1.filePath) == .orderedAscending }
        guard !documents.isEmpty else { return CorpusInventory() }
        let rows = Dictionary(grouping: try db.corpusRows(documentIDs: Set(documents.map(\.id))), by: \.documentID)
        let cards = try db.cardCounts()
        let gaps = examGaps(try db.listStudyArtifacts(kind: .pastExamDiff, limit: 40))
        let common = commonFolder(documents.map { folders(of: $0.filePath) })

        var units: [CorpusUnit] = []
        for document in documents {
            units += self.units(of: document, rows: rows[document.id] ?? [], commonFolders: common, cards: cards[document.id] ?? 0, gaps: gaps.byDocument[document.id] ?? [])
        }
        assignTerms(&units, rows: rows)
        let vectors = meanVectors(of: units, db: db)
        let groups = cluster(units, vectors: vectors)
        let clusters = groups.map { makeCluster($0.map { units[$0] }, vectors: $0.map { vectors?[$0] }) }
        let duration = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        let spelled = named(sorted(clusters)).map { cluster in
            var cluster = cluster
            let texts = cluster.documentIDs.prefix(6).flatMap { (rows[$0] ?? []).prefix(40).map(\.beginning) }
            cluster.title = respelled(cluster.title, texts: texts)
            var seen = Set<String>()
            cluster.keyTerms = cluster.keyTerms.map { respelled($0, texts: texts) }.filter { seen.insert($0.lowercased()).inserted }
            return cluster
        }
        return CorpusInventory(clusters: spelled, documentIDs: documents.map(\.id), durationMs: duration, openExamGaps: gaps.open)
    }

    // MARK: Units

    private static func units(of document: LibraryDocument, rows: [HippoDatabase.CorpusChunkRow], commonFolders: Int, cards: Int, gaps: [Int]) -> [CorpusUnit] {
        let title = HippoTextSanitizer.displayTitle(document.title)
        let kind = document.documentKind
        let folders = Array(self.folders(of: document.filePath).dropFirst(commonFolders))
        let role = role(of: document, kind: kind)
        func unit(_ pages: ClosedRange<Int>?, title: String, role: StudyDocumentRole, number: Int?) -> CorpusUnit {
            let own = pages.map { range in rows.filter { range.contains($0.page) } } ?? rows
            let count = pages?.count ?? max(1, document.pageCount)
            var headings: [String] = []
            var seen = Set<String>()
            for row in own {
                for part in row.breadcrumb.components(separatedBy: " > ").dropFirst() where !IndexTextPreparer.isGenericOutlineLabel(part) {
                    if part.count > 3, seen.insert(part).inserted { headings.append(part) }
                }
            }
            return CorpusUnit(
                id: pages.map { "\(document.id)|\($0.lowerBound)" } ?? document.id, documentID: document.id, title: title, pages: pages, kind: kind, role: role,
                folders: folders, pageCount: count, minutes: minutes(kind: kind, pages: count, characters: own.reduce(0) { $0 + $1.length }, isRecording: DocumentFormats.isAudioOrVideo(document.filePath)),
                headings: Array(headings.prefix(24)), terms: [], number: number, examGaps: gaps.filter { pages?.contains($0) ?? true }.count, cards: pages == nil ? cards : 0
            )
        }
        if document.pageCount >= bookPages, let chapters = chapters(of: document) {
            return chapters.map { unit($0.pages, title: $0.title, role: role == .exam || isExamTitle($0.title) ? .exam : .deepening, number: nil) }
        }
        return [unit(nil, title: title, role: role, number: number(in: title))]
    }

    /// Chapters of the level that divides the book into parts of a useful size.
    static func chapters(of document: LibraryDocument) -> [(title: String, pages: ClosedRange<Int>)]? {
        let toc = document.toc.filter { $0.pageNumber >= 1 && $0.pageNumber <= document.pageCount }
        for level in Set(toc.map(\.level)).sorted() {
            // Entries above this level begin a part as well.
            var entries: [TOCItem] = []
            for item in toc where item.level <= level { if entries.last?.pageNumber != item.pageNumber { entries.append(item) } else { entries[entries.count - 1] = item } }
            entries.sort { $0.pageNumber < $1.pageNumber }
            guard entries.count >= 4, entries.count <= 90 else { continue }
            var parts: [(String, ClosedRange<Int>)] = []
            for (i, item) in entries.enumerated() {
                let end = i + 1 < entries.count ? max(item.pageNumber, entries[i + 1].pageNumber - 1) : document.pageCount
                parts.append((HippoTextSanitizer.displayTitle(item.title), item.pageNumber...end))
            }
            // Everything before the first chapter (preface) belongs to it: no page may be lost.
            if parts[0].1.lowerBound > 1 { parts[0].1 = 1...parts[0].1.upperBound }
            return parts.map { (title: $0.0, pages: $0.1) }
        }
        return nil
    }

    /// About two minutes per page of text and one per slide, less for pages with little text.
    static func minutes(kind: DocumentKind, pages: Int, characters: Int, isRecording: Bool) -> Int {
        // Speech: about 900 characters per minute.
        if isRecording { return max(1, characters / 900) }
        let byPage = Double(pages) * (kind == .slides ? 1 : 2)
        let byText = Double(characters) / 900
        return max(1, Int(min(byPage, max(byText, Double(pages) * 0.5)).rounded()))
    }

    private static let examWords = ["altfrage", "altklausur", "klausur", "gedächtnisprotokoll", "gedaechtnisprotokoll", "prüfungsprotokoll", "pruefungsprotokoll", "prüfungsfragen",
                                    "pruefungsfragen", "past exam", "exam questions"]
    private static let overviewWords = ["überblick", "ueberblick", "übersicht", "uebersicht", "einführung", "einfuehrung", "grundlagen", "begriffsdefinition", "overview", "introduction"]

    static func isExamTitle(_ title: String) -> Bool {
        title.range(of: #"(?i)prüfungs|pruefungs|fragenpool|fragensammlung|repetitorium|glossar"#, options: .regularExpression) != nil
    }

    static func role(of document: LibraryDocument, kind: DocumentKind) -> StudyDocumentRole {
        let title = document.title.lowercased(), path = document.filePath.lowercased()
        if examWords.contains(where: { title.contains($0) || path.contains($0) }) { return .exam }
        if DocumentFormats.isAudioOrVideo(document.filePath) { return .recording }
        if kind == .slides || overviewWords.contains(where: title.contains) { return .overview }
        // A script of the whole subject is for repeating at the end, not a topic of its own.
        if title.contains("gesamtskript") || title.contains("komplettskript") { return .deepening }
        return kind == .book ? .deepening : .core
    }

    /// "VL_07_Schuss" → 7, "S 03 Verkehrsmedizin" → 103 (seminars follow the lectures), "3. Anatomie" → 3
    static func number(in title: String) -> Int? {
        func match(_ pattern: String) -> Int? {
            guard let range = title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            return Int(title[range].filter(\.isNumber).prefix(2))
        }
        if let n = match(#"\b(vl|vorlesung|lecture|v)[\s_\-.]*0*\d{1,2}(?!\d)"#) { return n }
        if let n = match(#"\b(s|seminar|kurs|übung|uebung|tag|woche|teil)[\s_\-.]*0*\d{1,2}(?!\d)"#) { return 100 + n }
        return match(#"^\s*0*\d{1,2}[\s_\-.)]+(?=\p{L})"#)
    }

    // MARK: Folders

    static func folders(of path: String) -> [String] { Array((path as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)) }

    /// Number of leading folders that nearly all documents have in common (a single file from elsewhere must not matter).
    static func commonFolder(_ paths: [[String]]) -> Int {
        var depth = 0
        var remaining = paths
        while true {
            let next = Dictionary(remaining.filter { $0.count > depth }.map { ($0[depth], 1) }, uniquingKeysWith: +).max { $0.value < $1.value }
            guard let next, next.value * 5 >= paths.count * 4 else { return depth }
            remaining = remaining.filter { $0.count > depth && $0[depth] == next.key }
            depth += 1
        }
    }

    /// "01_Vorlesungen" → "Vorlesungen"
    static func readableFolder(_ name: String) -> String {
        name.replacingOccurrences(of: #"(?i)^\d{1,2}[\s_\-.]++(?!semester|klasse|jahr|term)"#, with: "", options: .regularExpression).replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: Terms

    /// Words that are typical of a unit compared with the rest of the scope.
    private static func assignTerms(_ units: inout [CorpusUnit], rows: [String: [HippoDatabase.CorpusChunkRow]]) {
        var counts: [[String: (word: String, count: Double)]] = []
        var frequency: [String: Int] = [:]
        for unit in units {
            var own: [String: (String, Double)] = [:]
            func add(_ text: String, _ weight: Double) {
                for (word, count) in CrossReferenceRadar.wordCounts(text) {
                    let key = word.lowercased()
                    own[key] = (own[key]?.0 ?? word, (own[key]?.1 ?? 0) + weight * sqrt(Double(count)))
                }
            }
            add(topicTitle(unit.title), 4)
            add(unit.headings.joined(separator: " . "), 2)
            let source = rows[unit.documentID] ?? []
            add((unit.pages.map { range in source.filter { range.contains($0.page) } } ?? source).lazy.map(\.beginning).filter { !$0.isEmpty }.prefix(14).joined(separator: " "), 1)
            for key in own.keys { frequency[key, default: 0] += 1 }
            counts.append(own.mapValues { (word: $0.0, count: $0.1) })
        }
        let total = Double(units.count)
        for i in units.indices {
            units[i].terms = counts[i].values
                .map { entry in (entry.word, entry.count * log(1 + total / Double(frequency[entry.word.lowercased()] ?? 1))) }
                // Words of page templates ("Lesezeit") stand in every document of a source.
                .filter { units.count < 12 || Double(frequency[$0.0.lowercased()] ?? 1) < total * 0.3 }
                .sorted { ($0.1, $1.0) > ($1.1, $0.0) }
                .prefix(6).map(\.0)
        }
    }

    /// Title without numbering, version and semester: "vl-3-immundefekte-ws2122" → "immundefekte"
    static func topicTitle(_ title: String) -> String {
        var text = title.replacingOccurrences(of: "_", with: " ")
        text = text.replacingOccurrences(of: #"(?i)^\s*(vl|vorlesung|seminar|lecture|kapitel|s|v)[\s\-.]*\d{1,2}\b[\s\-.:]*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^\s*\d+(\.\d+)*[.)]?\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)[\s\-]+(ws|ss|sose|wise)[\s\-]*\d{2,4}([/\-]?\d{2})?\b|\bv\d\b"#, with: "", options: .regularExpression)
        if !text.contains(" ") { text = text.replacingOccurrences(of: "-", with: " ") }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–:."))
        return text.isEmpty ? title : text.prefix(1).uppercased() + text.dropFirst()
    }

    /// File names know no umlauts and no capitals: "gedeihstoerungen" and "zns" are written as in the documents.
    static func respelled(_ title: String, texts: [String]) -> String {
        func key(_ word: String) -> String {
            var key = word.lowercased()
            for (umlaut, plain) in [("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] { key = key.replacingOccurrences(of: umlaut, with: plain) }
            return key
        }
        let titleWords = title.split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }
        let wanted = Set(titleWords.map(key))
        guard !wanted.isEmpty else { return title }
        var counts: [String: [String: Int]] = [:]
        for text in texts {
            for word in text.split(whereSeparator: { !$0.isLetter }).map(String.init) where word.count >= 3 && wanted.contains(key(word)) { counts[key(word), default: [:]][word, default: 0] += 1 }
        }
        var result = title
        // A title with small and capital words was written with care: "Betreuung des sterbenden Menschen".
        let isCased = titleWords.contains { $0.count >= 5 && $0.first!.isLowercase } && titleWords.contains { $0.first!.isUppercase }
        for word in Set(titleWords) {
            guard let forms = counts[key(word)] else { continue }
            // Headings in capitals say nothing about a word; "ZNS" is written like that everywhere.
            let ordinary = word.count > 5 ? forms.filter { $0.key != $0.key.uppercased() } : forms
            guard let best = ordinary.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key, best != word else { continue }
            // Small in the running text says nothing about a title: "The Heart as a Pump" keeps its capitals.
            if best.lowercased() == word.lowercased(), isCased || (word.first!.isUppercase && best.first!.isLowercase) { continue }
            result = result.replacingOccurrences(of: "(?<![\\p{L}])\(word)(?![\\p{L}])", with: best, options: .regularExpression)
        }
        // Little words in the middle are small whatever the file is called.
        for word in ["Beim", "Bei", "Und", "Oder", "Mit", "Von", "Vom", "Der", "Die", "Das", "Des", "Dem", "Den", "Im", "In", "Am", "Zur", "Zum", "Nach", "Für", "Of", "The", "And"] {
            result = result.replacingOccurrences(of: "(?<=\\p{L} )\(word)(?= )", with: word.lowercased(), options: .regularExpression)
        }
        return result.prefix(1).uppercased() + result.dropFirst()
    }

    // MARK: Similarity

    /// Direction of each unit's meaning relative to the whole scope. Documents of one subject are all alike in absolute
    /// terms; what they differ in only shows after the common part has been taken away.
    private static func meanVectors(of units: [CorpusUnit], db: HippoDatabase) -> [[Float]]? {
        guard units.count > 2, let space = try? db.activeVectorSpace(), let index = try? db.vectorIndex(for: space), index.count > 0 else { return nil }
        var byDocument: [String: [(pages: ClosedRange<Int>?, unit: Int)]] = [:]
        for (i, unit) in units.enumerated() { byDocument[unit.documentID, default: []].append((unit.pages, i)) }
        let lookup = index.documentIDs.map { byDocument[$0] }
        var means = index.means(groups: units.count) { row in
            guard let candidates = lookup[Int(index.documentOfRow[row])] else { return nil }
            let page = Int(index.pageNumber[row])
            return candidates.first { $0.pages?.contains(page) ?? true }?.unit
        }
        let dimension = vDSP_Length(index.dimension)
        func normalise(_ v: inout [Float]) -> Bool {
            var square: Float = 0
            vDSP_svesq(v, 1, &square, dimension)
            guard square > 1e-9 else { return false }
            var factor = 1 / square.squareRoot()
            vDSP_vsmul(v, 1, &factor, &v, 1, dimension)
            return true
        }
        var centre = [Float](repeating: 0, count: index.dimension)
        var used: Float = 0
        for i in means.indices where normalise(&means[i]) {
            vDSP_vadd(centre, 1, means[i], 1, &centre, 1, dimension)
            used += 1
        }
        guard used > 2 else { return nil }
        vDSP_vsdiv(centre, 1, &used, &centre, 1, dimension)
        for i in means.indices {
            guard means[i].contains(where: { $0 != 0 }) else { continue }
            vDSP_vsub(centre, 1, means[i], 1, &means[i], 1, dimension)
            _ = normalise(&means[i])
        }
        return means
    }

    /// Beginnings of the long words of a title: "Schussverletzungen" and "Schuss" have the same one.
    static func stems(_ title: String) -> Set<String> {
        // File names write umlauts as "ae", titles as "ä".
        var text = topicTitle(title).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for (long, short) in [("ae", "a"), ("oe", "o"), ("ue", "u")] { text = text.replacingOccurrences(of: long, with: short) }
        return Set(text.split { !$0.isLetter }.filter { $0.count >= 5 }.map { String($0.prefix(6)) })
    }

    /// Average-linkage grouping: the two most similar groups are joined until none are similar enough.
    static func cluster(_ units: [CorpusUnit], vectors: [[Float]]?) -> [[Int]] {
        let n = units.count
        guard n > 1 else { return n == 1 ? [[0]] : [] }
        let stems = units.map { self.stems($0.title) }
        var stemCount: [String: Int] = [:]
        for set in stems { for stem in set { stemCount[stem, default: 0] += 1 } }
        let folderSize = Dictionary(units.map { ($0.folders, 1) }, uniquingKeysWith: +)

        var similarity = [Float](repeating: 0, count: n * n)
        if let vectors {
            // All pairs at once: X · Xᵀ
            let dimension = vectors[0].count
            let flat = vectors.flatMap { $0 }
            var transposed = [Float](repeating: 0, count: flat.count)
            vDSP_mtrans(flat, 1, &transposed, 1, vDSP_Length(dimension), vDSP_Length(n))
            vDSP_mmul(flat, 1, transposed, 1, &similarity, 1, vDSP_Length(n), vDSP_Length(n), vDSP_Length(dimension))
        }
        let rarest = max(4, n / 12)
        for a in 0..<n {
            for b in (a + 1)..<n where a + 1 < n {
                var s = vectors == nil ? 0 : 0.75 * max(0, similarity[a * n + b])
                // A common folder means more the fewer documents it has.
                if units[a].folders == units[b].folders, !units[a].folders.isEmpty, units[a].documentID != units[b].documentID {
                    let size = folderSize[units[a].folders] ?? 1
                    if size <= maximumUnits * 2 { s += vectors == nil ? 0.30 : 0.10 }
                }
                let common = stems[a].intersection(stems[b]).filter { stemCount[$0, default: 0] <= rarest }
                if !common.isEmpty { s += (vectors == nil ? 0.5 : 0.22) * Float(common.count) / Float(max(1, min(stems[a].count, stems[b].count))) }
                if units[a].role == .exam || units[b].role == .exam { s = 0 }
                similarity[a * n + b] = s
                similarity[b * n + a] = s
            }
            similarity[a * n + a] = -1
        }

        let pairs = similarity
        var members: [[Int]?] = (0..<n).map { [$0] }
        var minutes = units.map(\.minutes)
        var best = [Int](repeating: 0, count: n)
        func findBest(_ i: Int) {
            var value: Float = -.infinity
            var at: vDSP_Length = 0
            similarity.withUnsafeBufferPointer { vDSP_maxvi($0.baseAddress! + i * n, 1, &value, &at, vDSP_Length(n)) }
            best[i] = Int(at)
        }
        for i in 0..<n { findBest(i) }
        while true {
            var pair: (Int, Int, Float)?
            for i in 0..<n where members[i] != nil {
                let s = similarity[i * n + best[i]]
                if s >= mergeThreshold, s > pair?.2 ?? 0 { pair = (i, best[i], s) }
            }
            guard let (a, b, _) = pair, let left = members[a], let right = members[b] else { break }
            if left.count + right.count > maximumUnits || minutes[a] + minutes[b] > maximumMinutes {
                // Too large together: they stay neighbours, but not one step.
                similarity[a * n + b] = -1
                similarity[b * n + a] = -1
                findBest(a)
                findBest(b)
                continue
            }
            let wa = Float(left.count), wb = Float(right.count)
            for k in 0..<n where members[k] != nil && k != a && k != b {
                let x = similarity[a * n + k], y = similarity[b * n + k]
                let s = x < 0 || y < 0 ? -1 : (wa * x + wb * y) / (wa + wb)
                similarity[a * n + k] = s
                similarity[k * n + a] = s
            }
            members[a] = left + right
            minutes[a] += minutes[b]
            members[b] = nil
            for k in 0..<n {
                similarity[b * n + k] = -1
                similarity[k * n + b] = -1
            }
            findBest(a)
            for k in 0..<n where members[k] != nil && k != a && (best[k] == a || best[k] == b) { findBest(k) }
        }
        return attachSingles(members.compactMap { $0 }, units: units, pairs: pairs)
    }

    /// Single documents join the group they are closest to, when it still has room.
    private static func attachSingles(_ groups: [[Int]], units: [CorpusUnit], pairs: [Float]) -> [[Int]] {
        var groups = groups
        let n = units.count
        for single in groups.filter({ $0.count == 1 }).map({ $0[0] }) where units[single].role != .exam {
            guard let own = groups.firstIndex(of: [single]) else { continue } // has received company in the meantime
            var best: (group: Int, value: Float)?
            for (g, group) in groups.enumerated() where g != own && group.count < maximumUnits {
                guard group.reduce(units[single].minutes, { $0 + units[$1].minutes }) <= maximumMinutes else { continue }
                // Its two closest members count: a long group must not dilute the match.
                let closest = group.map { pairs[single * n + $0] }.sorted(by: >).prefix(2)
                let value = closest.reduce(0, +) / Float(closest.count)
                if value > best?.value ?? attachThreshold { best = (g, value) }
            }
            guard let best else { continue }
            groups[best.group].append(single)
            groups.remove(at: own)
        }
        return groups
    }

    // MARK: Clusters

    private static func makeCluster(_ units: [CorpusUnit], vectors: [[Float]?]) -> CorpusTopicCluster {
        let ordered = units.sorted { a, b in
            if a.role != b.role { return a.role.order < b.role.order }
            if a.number != b.number { return (a.number ?? 999) < (b.number ?? 999) }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        // Terms that several documents share describe the topic best.
        var score: [String: (word: String, count: Int, rank: Int)] = [:]
        for unit in ordered {
            for (rank, term) in unit.terms.enumerated() {
                let key = term.lowercased()
                score[key] = (score[key]?.word ?? term, (score[key]?.count ?? 0) + 1, min(score[key]?.rank ?? 99, rank))
            }
        }
        let terms = score.values.sorted { ($0.count, $1.rank, $1.word) > ($1.count, $0.rank, $0.word) }.prefix(6).map(\.word)
        let folder = Dictionary(grouping: ordered.filter { $0.pages == nil }, by: \.folders).max { ($0.value.count, $1.key.joined()) < ($1.value.count, $0.key.joined()) }?.key ?? ordered[0].folders
        return CorpusTopicCluster(id: ordered[0].id, title: title(of: ordered, vectors: vectors, units: units), folder: folder.suffix(2).map(readableFolder).joined(separator: " › "),
                                  units: ordered, keyTerms: Array(terms))
    }

    /// The document closest to the middle of the group names it; short, plain titles are preferred.
    private static func title(of ordered: [CorpusUnit], vectors: [[Float]?], units: [CorpusUnit]) -> String {
        guard ordered.count > 1 else { return topicTitle(ordered[0].title) }
        // A small folder that is completely in this group has already been named by the user.
        let named = Dictionary(grouping: units.filter { $0.pages == nil && !$0.folders.isEmpty }, by: \.folders).filter { $0.value.count >= 2 && $0.value.count * 10 >= units.count * 6 }
        if let folder = named.max(by: { $0.value.count < $1.value.count })?.key.last.map(readableFolder), !genericFolders.contains(folder.lowercased()) { return folder }
        let known = zip(units, vectors).compactMap { unit, vector in vector.map { (unit, $0) } }
        guard let first = known.first else { return topicTitle(ordered[0].title) }
        var centre = [Float](repeating: 0, count: first.1.count)
        for (_, vector) in known { vDSP_vadd(centre, 1, vector, 1, &centre, 1, vDSP_Length(centre.count)) }
        let best = known.max { a, b in value(a, centre) < value(b, centre) }
        return topicTitle((best?.0 ?? ordered[0]).title)
    }

    /// Folders that say what kind of material they hold, not what it is about.
    private static let genericFolders: Set<String> = ["vorlesungen", "vorlesung", "seminare", "seminar", "zusammenfassungen", "zusammenfassung", "skripte", "skript", "folien", "bücher",
                                                      "buecher", "lehrbücher", "material", "unterlagen", "downloads", "dokumente", "pdf", "pdfs", "lectures", "slides", "books", "notes",
                                                      "gesamtskript", "pruefungsprotokolle", "prüfungsprotokolle"]

    private static func value(_ entry: (CorpusUnit, [Float]), _ centre: [Float]) -> Float {
        var dot: Float = 0
        vDSP_dotpr(entry.1, 1, centre, 1, &dot, vDSP_Length(centre.count))
        // File names such as "vl-20-zns-ws2122" make poor headings.
        let isFileName = entry.0.title == entry.0.title.lowercased()
        return dot - (isFileName ? 0.25 : 0) - Float(max(0, topicTitle(entry.0.title).count - 32)) * 0.02 - (entry.0.pages == nil ? 0 : 0.3)
    }

    /// Lectures in their order, then folder by folder, chapters of books at their place, exam material last.
    private static func sorted(_ clusters: [CorpusTopicCluster]) -> [CorpusTopicCluster] {
        func isExam(_ c: CorpusTopicCluster) -> Bool { c.units.allSatisfy { $0.role == .exam } }
        // Each series of lectures has its own numbers; two courses must not be shuffled into each other.
        let series = Set(clusters.flatMap(\.units).filter { $0.number != nil }.map { courseFolder($0) }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        func key(_ c: CorpusTopicCluster) -> (Int, Int, String, Int) {
            let number = c.units.compactMap { unit in unit.number.map { (series.firstIndex(of: courseFolder(unit)) ?? 0) * 1000 + $0 } }.min()
            let chapter = c.units.allSatisfy { $0.pages != nil || $0.role == .deepening } ? c.units.compactMap(\.pages?.lowerBound).min() ?? 9999 : 0
            return (isExam(c) ? 3 : (number != nil ? 0 : (chapter > 0 ? 2 : 1)), number ?? 0, c.folder.isEmpty ? c.title : c.folder, chapter)
        }
        return clusters.sorted { a, b in
            let x = key(a), y = key(b)
            if x.0 != y.0 { return x.0 < y.0 }
            if x.1 != y.1 { return x.1 < y.1 }
            if x.2 != y.2 { return x.2.localizedStandardCompare(y.2) == .orderedAscending }
            if x.3 != y.3 { return x.3 < y.3 }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// Folder of a course: lectures and seminars lie next to each other in it.
    private static func courseFolder(_ unit: CorpusUnit) -> String {
        let folders = genericFolders.contains(readableFolder(unit.folders.last ?? "").lowercased()) ? Array(unit.folders.dropLast()) : unit.folders
        return folders.joined(separator: "/")
    }

    /// Two groups of the same folder need different names.
    private static func named(_ clusters: [CorpusTopicCluster]) -> [CorpusTopicCluster] {
        let counts = Dictionary(clusters.map { ($0.title, 1) }, uniquingKeysWith: +)
        return clusters.map { cluster in
            guard counts[cluster.title, default: 0] > 1 else { return cluster }
            var renamed = cluster
            let own = cluster.units.lazy.map { topicTitle($0.title) }.first { $0 != cluster.title } ?? cluster.keyTerms.first
            if let own { renamed.title = "\(cluster.title): \(own)" }
            return renamed
        }
    }

    // MARK: Past exams

    /// Pages where questions of past exams are answered only partly, and questions without any match.
    private static func examGaps(_ artifacts: [StudyArtifact]) -> (byDocument: [String: [Int]], open: [String]) {
        var byDocument: [String: [Int]] = [:]
        var open: [String] = []
        for artifact in artifacts where artifact.lifecycleState != .trashed {
            for item in artifact.payload(ExamCoverageReport.self)?.items ?? [] where item.status != .covered {
                if let hit = item.evidence.first { byDocument[hit.documentID, default: []].append(hit.pageNumber) } else { open.append(String(item.question.question.prefix(160))) }
            }
        }
        return (byDocument, Array(open.prefix(30)))
    }
}
