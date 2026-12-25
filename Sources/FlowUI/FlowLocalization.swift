import Foundation
import SwiftUI

extension Text {
    /// Text for the Flow components, which take plain `String`s: looks the string up in the app's string table
    /// (German keys, English table – see Scripts/translations_en.py) and shows it verbatim, so file paths or model
    /// names are never parsed as Markdown.
    public init(flow string: String) {
        self.init(verbatim: Bundle.main.localizedString(forKey: string, value: string, table: nil))
    }
}

extension String {
    /// The string from the app's string table (German key → current interface language).
    public var flowLocalized: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }
}
