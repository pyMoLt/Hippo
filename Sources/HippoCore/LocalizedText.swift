import Foundation

public enum InterfaceText {
    /// Where the strings come from. Only the command-line tool changes this, once, before it prints anything.
    nonisolated(unsafe) public static var bundle: Bundle = .main
}

/// Something the caller asked for does not exist. Kept as key and values, because the command-line tool may speak
/// another language than the app that answers it.
public struct HippoNotFound: Error, CustomStringConvertible {
    public let key: String
    public let values: [String]
    public init(_ key: String, _ values: String...) { (self.key, self.values) = (key, values) }

    public var description: String { text(in: nil) }

    public func text(in language: String?) -> String {
        let table = language.flatMap { Bundle.main.url(forResource: $0, withExtension: "lproj") }.flatMap(Bundle.init(url:)) ?? InterfaceText.bundle
        return String(format: table.localizedString(forKey: key, value: key, table: nil), arguments: values)
    }
}

extension String {
    /// The label of a figure as it is shown. Figures without one of their own are stored as "Abb. S.7-1", and text
    /// recognition likes to read "Figure 1:" as "Figure l..".
    public var shownFigureLabel: String {
        if hasPrefix("Abb. S.") { return "Abb. S.%@".localizedText(String(dropFirst(7))) }
        let digits = replacingOccurrences(of: #"^(\p{L}+\.?)\s+l(?=[.:\s]|$)"#, with: "$1 1", options: .regularExpression)
        return digits.replacingOccurrences(of: #"(?<=\d)[.:\s]+$"#, with: "", options: .regularExpression)
    }

    /// "Figure l.. Curves" is how text recognition reads "Figure 1: Curves". A capital I is a Roman one and stays.
    public var shownFigureCaption: String {
        replacingOccurrences(of: #"^(Figure|Fig\.|Abbildung|Abb\.|Table|Tabelle|Tab\.)\s+l(?:\.{1,2}|:)\s"#, with: "$1 1: ", options: .regularExpression)
    }

    /// "1 Dok.", "12 Dok."
    public static func documentCount(_ count: Int) -> String {
        count == 1 ? "1 Dok.".localizedText() : "%@ Dok.".localizedText(count.formatted())
    }

    /// The string in the interface language (German key → string table of the app) with its values filled in.
    /// For messages that are put together outside of SwiftUI views, such as errors and progress texts.
    public func localizedText(_ values: String...) -> String {
        let format = InterfaceText.bundle.localizedString(forKey: self, value: self, table: nil)
        return values.isEmpty ? format : String(format: format, arguments: values)
    }
}
