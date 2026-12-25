import CryptoKit
import Foundation
import SQLite3

/// Exports Hippo `StudyCard` decks (including Image Occlusion cards with embedded cropped figures)
/// as standard Anki `.apkg` packages importable by Anki Desktop and AnkiMobile.
public enum AnkiExporter {
    public enum ExportError: Error, LocalizedError {
        case emptyDeck
        case sqliteFailed(String)
        case zipFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptyDeck: return "Keine Karteikarten zum Exportieren vorhanden.".localizedText()
            case .sqliteFailed(let msg): return "Anki-Datenbank konnte nicht erstellt werden: %@".localizedText(msg)
            case .zipFailed(let msg): return "Anki-Paket (.apkg) konnte nicht gepackt werden: %@".localizedText(msg)
            }
        }
    }

    /// Deterministic Anki note GUID derived from SHA-256 of `(documentID, kind, front, back)` so
    /// re-exporting a deck updates existing notes in Anki Desktop/Mobile instead of creating duplicates.
    public static func stableNoteGUID(for card: StudyCard) -> String {
        let canonical = "\(card.documentID)|\(card.kind.rawValue)|\(card.front.lowercased())|\(card.back.lowercased())"
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var out = ""
        out.reserveCapacity(10)
        for byte in digest.prefix(10) {
            out.append(alphabet[Int(byte) % alphabet.count])
        }
        return out
    }

    /// Writes a standards-compliant `.apkg` archive to `destinationURL`.
    public static func exportAPKG(
        cards: [StudyCard],
        deckName: String,
        to destinationURL: URL
    ) throws {
        guard !cards.isEmpty else { throw ExportError.emptyDeck }

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("hippo-anki-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let dbURL = workDir.appendingPathComponent("collection.anki2")
        let mediaURL = workDir.appendingPathComponent("media")

        // 1. Copy referenced figure images into workDir as numeric media keys ("0", "1", …)
        var mediaMap: [String: String] = [:]
        var pathToMediaName: [String: String] = [:]
        var mediaIndex = 0
        for card in cards where !card.figureImagePath.isEmpty {
            let path = card.figureImagePath
            if pathToMediaName[path] != nil { continue }
            guard fm.fileExists(atPath: path) else { continue }
            let ext = URL(fileURLWithPath: path).pathExtension.isEmpty ? "png" : URL(fileURLWithPath: path).pathExtension
            let cleanName = "hippo_fig_\(mediaIndex).\(ext)"
            let dest = workDir.appendingPathComponent("\(mediaIndex)")
            try fm.copyItem(at: URL(fileURLWithPath: path), to: dest)
            mediaMap["\(mediaIndex)"] = cleanName
            pathToMediaName[path] = cleanName
            mediaIndex += 1
        }
        let mediaData = try JSONSerialization.data(withJSONObject: mediaMap, options: [.sortedKeys])
        try mediaData.write(to: mediaURL)

        // 2. Build Anki SQLite schema (collection.anki2)
        var db: OpaquePointer?
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let db else {
            throw ExportError.sqliteFailed("sqlite3_open")
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE col (
            id integer primary key, crt integer not null, mod integer not null,
            scm integer not null, ver integer not null, dty integer not null,
            usn integer not null, ls integer not null, conf text not null,
            models text not null, decks text not null, dconf text not null, tags text not null
        );
        CREATE TABLE notes (
            id integer primary key, guid text not null, mid integer not null,
            mod integer not null, usn integer not null, tags text not null,
            flds text not null, sfld text not null, csum integer not null,
            flags integer not null, data text not null
        );
        CREATE TABLE cards (
            id integer primary key, nid integer not null, did integer not null,
            ord integer not null, mod integer not null, usn integer not null,
            type integer not null, queue integer not null, due integer not null,
            ivl integer not null, factor integer not null, reps integer not null,
            lapses integer not null, left integer not null, odue integer not null,
            odid integer not null, flags integer not null, data text not null
        );
        CREATE TABLE revlog (
            id integer primary key, cid integer not null, usn integer not null,
            ease integer not null, ivl integer not null, lastIvl integer not null,
            factor integer not null, time integer not null, type integer not null
        );
        CREATE TABLE graves (usn integer not null, oid integer not null, type integer not null);
        """
        if sqlite3_exec(db, schema, nil, nil, nil) != SQLITE_OK {
            throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
        }

        let nowSec = Int64(Date().timeIntervalSince1970)
        let nowMs = nowSec * 1000
        let deckID: Int64 = 1_700_000_000_001
        let basicModelID: Int64 = 1_700_000_000_002
        let clozeModelID: Int64 = 1_700_000_000_003

        let css = """
        .card { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 18px; text-align: left; color: #1d1d1f; background: #ffffff; padding: 16px; line-height: 1.45; }
        .cloze { font-weight: 700; color: #8b3dff; }
        .source { font-size: 12px; color: #6e6e73; margin-top: 14px; border-top: 1px solid #e5e5ea; padding-top: 8px; }
        .occ-wrap { position: relative; display: inline-block; max-width: 100%; }
        .occ-wrap img { display: block; max-width: 100%; border-radius: 8px; }
        .occ-box { position: absolute; background: #c93b6b; border: 2px solid #ffffff; border-radius: 4px; box-sizing: border-box; }
        .occ-box.reveal { background: rgba(201, 59, 107, 0.16); border: 2px dashed #c93b6b; }
        """

        let modelsObj: [String: Any] = [
            "\(basicModelID)": [
                "id": basicModelID,
                "name": "Hippo Study Card",
                "type": 0,
                "mod": nowSec,
                "usn": -1,
                "sortf": 0,
                "did": deckID,
                "tmpls": [[
                    "name": "Card 1",
                    "ord": 0,
                    "qfmt": "{{Front}}",
                    "afmt": "{{FrontSide}}<hr id=answer>{{Back}}<div class=\"source\">{{Source}}</div>",
                    "bqfmt": "",
                    "bafmt": "",
                    "did": NSNull(),
                ]],
                "flds": [
                    ["name": "Front", "ord": 0, "sticky": false, "rtl": false, "font": "Arial", "size": 18, "media": []],
                    ["name": "Back", "ord": 1, "sticky": false, "rtl": false, "font": "Arial", "size": 18, "media": []],
                    ["name": "Source", "ord": 2, "sticky": false, "rtl": false, "font": "Arial", "size": 12, "media": []],
                ],
                "css": css,
                "latexPre": "",
                "latexPost": "",
                "req": [[0, "all", [0]]],
                "tags": [],
                "vers": [],
            ],
            "\(clozeModelID)": [
                "id": clozeModelID,
                "name": "Hippo Cloze Card",
                "type": 1,
                "mod": nowSec,
                "usn": -1,
                "sortf": 0,
                "did": deckID,
                "tmpls": [[
                    "name": "Cloze",
                    "ord": 0,
                    "qfmt": "{{cloze:Text}}",
                    "afmt": "{{cloze:Text}}<br><div class=\"source\">{{Extra}}{{Source}}</div>",
                    "bqfmt": "",
                    "bafmt": "",
                    "did": NSNull(),
                ]],
                "flds": [
                    ["name": "Text", "ord": 0, "sticky": false, "rtl": false, "font": "Arial", "size": 18, "media": []],
                    ["name": "Extra", "ord": 1, "sticky": false, "rtl": false, "font": "Arial", "size": 14, "media": []],
                    ["name": "Source", "ord": 2, "sticky": false, "rtl": false, "font": "Arial", "size": 12, "media": []],
                ],
                "css": css,
                "latexPre": "",
                "latexPost": "",
                "req": [[0, "any", [0]]],
                "tags": [],
                "vers": [],
            ],
        ]

        let decksObj: [String: Any] = [
            "1": ["id": 1, "name": "Default", "mod": nowSec, "usn": 0, "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0], "collapsed": false, "browserCollapsed": false, "desc": "", "dyn": 0, "conf": 1, "extendNew": 10, "extendRev": 50],
            "\(deckID)": ["id": deckID, "name": deckName.isEmpty ? "Hippo" : deckName, "mod": nowSec, "usn": -1, "lrnToday": [0, 0], "revToday": [0, 0], "newToday": [0, 0], "timeToday": [0, 0], "collapsed": false, "browserCollapsed": false, "desc": "Exportiert aus Hippo", "dyn": 0, "conf": 1, "extendNew": 20, "extendRev": 200],
        ]
        let dconfObj: [String: Any] = [
            "1": ["id": 1, "name": "Default", "mod": 0, "usn": 0, "maxTaken": 60, "autoplay": true, "timer": 0, "replayq": true,
                  "new": ["bury": false, "delays": [1, 10], "initialFactor": 2500, "ints": [1, 4, 7], "order": 1, "perDay": 20],
                  "rev": ["bury": false, "ease4": 1.3, "fuzz": 0.05, "ivlFct": 1, "maxIvl": 36500, "perDay": 200],
                  "lapse": ["delays": [10], "leechAction": 0, "leechFails": 8, "minInt": 1, "mult": 0]]
        ]
        let confObj: [String: Any] = [
            "activeDecks": [deckID], "curDeck": deckID, "newSpread": 0, "collapseTime": 1200,
            "timeLim": 0, "estTimes": true, "dueCounts": true, "curModel": "\(basicModelID)",
            "nextPos": cards.count + 1, "sortType": "noteFld", "sortBackwards": false, "addToCur": true,
        ]

        func jsonString(_ obj: Any) throws -> String {
            let d = try JSONSerialization.data(withJSONObject: obj, options: [])
            return String(decoding: d, as: UTF8.self)
        }

        try execBind(
            db,
            sql: "INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, 0, 0, ?, ?, ?, ?, '{}')",
            ints: [nowSec, nowMs, nowMs],
            texts: [try jsonString(confObj), try jsonString(modelsObj), try jsonString(decksObj), try jsonString(dconfObj)]
        )

        // 3. Insert notes & cards
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var noteStmt: OpaquePointer?
        var cardStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO notes VALUES (?, ?, ?, ?, -1, ?, ?, ?, ?, 0, '')", -1, &noteStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "INSERT INTO cards VALUES (?, ?, ?, 0, ?, -1, 0, 0, ?, ?, 2500, ?, ?, 0, 0, 0, 0, '')", -1, &cardStmt, nil) == SQLITE_OK else {
            throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(noteStmt); sqlite3_finalize(cardStmt) }

        for (i, card) in cards.enumerated() {
            let noteID = nowMs + Int64(i * 2 + 1)
            let cardID = nowMs + Int64(i * 2 + 2)
            let mediaName = pathToMediaName[card.figureImagePath]
            let isCloze = card.kind == .cloze && card.front.contains("{{c")
            let targetModelID = isCloze ? clozeModelID : basicModelID
            let guid = stableNoteGUID(for: card)
            let (frontHTML, backHTML) = renderHTML(card: card, mediaName: mediaName)
            let sourceHTML = escapeHTML([card.sourceTitle, card.pageNumber > 0 ? "S. \(card.pageNumber)" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
            let flds: String
            if isCloze {
                let extraHTML = backHTML.isEmpty ? "" : "\(backHTML) · "
                flds = "\(frontHTML)\u{1F}\(extraHTML)\u{1F}\(sourceHTML)"
            } else {
                flds = "\(frontHTML)\u{1F}\(backHTML)\u{1F}\(sourceHTML)"
            }
            let sfld = card.front.replacingOccurrences(of: "\n", with: " ")
            let tagStr = card.tags.isEmpty ? "" : " " + card.tags.map { $0.replacingOccurrences(of: " ", with: "_") }.joined(separator: " ") + " "
            let csum = Int64(abs(sfld.hashValue) % 2_000_000_000)

            sqlite3_reset(noteStmt)
            sqlite3_bind_int64(noteStmt, 1, noteID)
            sqlite3_bind_text(noteStmt, 2, guid, -1, transient)
            sqlite3_bind_int64(noteStmt, 3, targetModelID)
            sqlite3_bind_int64(noteStmt, 4, nowSec)
            sqlite3_bind_text(noteStmt, 5, tagStr, -1, transient)
            sqlite3_bind_text(noteStmt, 6, flds, -1, transient)
            sqlite3_bind_text(noteStmt, 7, sfld, -1, transient)
            sqlite3_bind_int64(noteStmt, 8, csum)
            guard sqlite3_step(noteStmt) == SQLITE_DONE else {
                throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
            }

            sqlite3_reset(cardStmt)
            sqlite3_bind_int64(cardStmt, 1, cardID)
            sqlite3_bind_int64(cardStmt, 2, noteID)
            sqlite3_bind_int64(cardStmt, 3, deckID)
            sqlite3_bind_int64(cardStmt, 4, nowSec)
            sqlite3_bind_int64(cardStmt, 5, Int64(i + 1))
            sqlite3_bind_int64(cardStmt, 6, Int64(card.scheduledDays.rounded()))
            sqlite3_bind_int64(cardStmt, 7, Int64(card.reps))
            sqlite3_bind_int64(cardStmt, 8, Int64(card.lapses))
            guard sqlite3_step(cardStmt) == SQLITE_DONE else {
                throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
            }
        }

        // 4. Zip workDir contents into destinationURL (.apkg)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = workDir
        var args = ["-q", destinationURL.path, "collection.anki2", "media"]
        for key in mediaMap.keys.sorted() { args.append(key) }
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ExportError.zipFailed(errText.isEmpty ? "exit \(proc.terminationStatus)" : errText)
        }
    }

    private static func renderHTML(card: StudyCard, mediaName: String?) -> (front: String, back: String) {
        let frontText = escapeHTML(card.front).replacingOccurrences(of: "\n", with: "<br>")
        let backText = escapeHTML(card.back).replacingOccurrences(of: "\n", with: "<br>")

        guard card.kind == .occlusion, let mediaName, !card.occlusions.isEmpty else {
            if let mediaName {
                let img = "<div style=\"margin-top:10px\"><img src=\"\(mediaName)\" style=\"max-width:100%;border-radius:8px\"></div>"
                return (frontText + img, backText)
            }
            return (frontText, backText)
        }

        func occlusionHTML(reveal: Bool) -> String {
            var boxes = ""
            for mask in card.occlusions {
                let style = String(
                    format: "left:%.2f%%;top:%.2f%%;width:%.2f%%;height:%.2f%%;",
                    mask.x * 100, mask.y * 100, mask.width * 100, mask.height * 100
                )
                let cls = reveal ? "occ-box reveal" : "occ-box"
                boxes += "<div class=\"\(cls)\" style=\"\(style)\"></div>"
            }
            return "<div class=\"occ-wrap\"><img src=\"\(mediaName)\">\(boxes)</div>"
        }

        let front = (frontText.isEmpty ? "" : "<div style=\"margin-bottom:8px\">\(frontText)</div>") + occlusionHTML(reveal: false)
        let labels = card.occlusions.map(\.label).filter { !$0.isEmpty }.joined(separator: " · ")
        let extraBack = [backText, escapeHTML(labels)].filter { !$0.isEmpty }.joined(separator: "<br>")
        let back = occlusionHTML(reveal: true) + (extraBack.isEmpty ? "" : "<div style=\"margin-top:10px\">\(extraBack)</div>")
        return (front, back)
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func execBind(_ db: OpaquePointer, sql: String, ints: [Int64], texts: [String]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var idx: Int32 = 1
        for v in ints { sqlite3_bind_int64(stmt, idx, v); idx += 1 }
        for s in texts { sqlite3_bind_text(stmt, idx, s, -1, transient); idx += 1 }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ExportError.sqliteFailed(String(cString: sqlite3_errmsg(db)))
        }
    }
}
