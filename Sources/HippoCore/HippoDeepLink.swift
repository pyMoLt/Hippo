import Foundation

/// Deep-link actions for the `hippo://` URL scheme (also used by study cards and external automations).
///
/// Supported routes:
/// - `hippo://search?q=<query>[&kind=slides|script|book|recording][&content=all|text|figures|tables]`
/// - `hippo://ask?q=<query>`
/// - `hippo://quicksearch[?q=<query>]`
/// - `hippo://open?doc=<id-or-title>[&page=<n>][&q=<snippet>]`
/// - `hippo://import?path=<file-path>`
public enum HippoDeepLink: Equatable, Sendable {
    case search(query: String, kind: DocumentKind? = nil, content: SearchContentMode? = nil)
    case ask(query: String)
    case quickSearch(query: String? = nil)
    case openDocument(documentQuery: String, page: Int? = nil, highlight: String? = nil)
    case importFile(url: URL)

    public static let scheme = "hippo"

    public static func parse(_ url: URL) -> HippoDeepLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == Self.scheme else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

        let rawHost = (comps.host ?? "").lowercased()
        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let route = rawHost.isEmpty ? (pathSegments.first?.lowercased() ?? "") : rawHost

        var params: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let value = item.value {
                params[item.name.lowercased()] = value
            }
        }

        func firstNonEmpty(_ keys: String...) -> String? {
            for k in keys {
                if let v = params[k]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                    return v
                }
            }
            return nil
        }

        switch route {
        case "search", "suchen", "find":
            guard let q = firstNonEmpty("q", "query", "text") else { return nil }
            let kind = firstNonEmpty("kind", "type").flatMap { parseDocumentKind($0) }
            let content = firstNonEmpty("content", "mode").flatMap { SearchContentMode(rawValue: $0.lowercased()) }
            return .search(query: q, kind: kind, content: content)

        case "ask", "fragen", "question":
            guard let q = firstNonEmpty("q", "query", "question", "text") else { return nil }
            return .ask(query: q)

        case "quicksearch", "quick", "spotlight":
            return .quickSearch(query: firstNonEmpty("q", "query", "text"))

        case "open", "doc", "document", "reader":
            let doc = firstNonEmpty("doc", "document", "id", "title")
                ?? (rawHost == "open" ? pathSegments.first : nil)
            guard let doc, !doc.isEmpty else { return nil }
            let page = firstNonEmpty("page", "p").flatMap { Int($0) }.map { max(1, $0) }
            let highlight = firstNonEmpty("q", "highlight", "snippet", "text")
            return .openDocument(documentQuery: doc, page: page, highlight: highlight)

        case "import", "ingest":
            guard let rawPath = firstNonEmpty("path", "file", "url") else { return nil }
            if rawPath.hasPrefix("file://"), let fileURL = URL(string: rawPath), fileURL.isFileURL {
                return .importFile(url: fileURL)
            }
            let expanded = (rawPath as NSString).expandingTildeInPath
            return .importFile(url: URL(fileURLWithPath: expanded))

        default:
            // Fallback: `hippo://?q=...` opens search directly.
            if let q = firstNonEmpty("q", "query") {
                return .search(query: q)
            }
            return nil
        }
    }

    public static func parseDocumentKind(_ raw: String) -> DocumentKind? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = DocumentKind(rawValue: lower) { return exact }
        switch lower {
        case "folie", "folien", "slide", "vorlesung": return .slides
        case "skript", "skripte", "notes", "note": return .script
        case "buch", "bücher", "buecher", "books", "lehrbuch": return .book
        case "aufnahme", "aufnahmen", "recordings", "audio", "video": return .recording
        default: return nil
        }
    }

    // MARK: URL Builders

    public static func searchURL(query: String, kind: DocumentKind? = nil, content: SearchContentMode? = nil) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "search"
        var items = [URLQueryItem(name: "q", value: query)]
        if let kind { items.append(URLQueryItem(name: "kind", value: kind.rawValue)) }
        if let content { items.append(URLQueryItem(name: "content", value: content.rawValue)) }
        comps.queryItems = items
        return comps.url
    }

    public static func askURL(query: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "ask"
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        return comps.url
    }

    public static func openDocumentURL(documentID: String, page: Int? = nil, highlight: String? = nil) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "open"
        var items = [URLQueryItem(name: "doc", value: documentID)]
        if let page, page >= 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        if let highlight, !highlight.isEmpty { items.append(URLQueryItem(name: "q", value: highlight)) }
        comps.queryItems = items
        return comps.url
    }
}
