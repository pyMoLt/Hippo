import AppKit
import HippoCore
import UniformTypeIdentifiers

/// The one place that asks where a file goes.
@MainActor
enum ExportPanel {
    /// Nil when the user cancels. Test runs (`HIPPO_EXPORT_DIR`) get a file in that folder without a dialog.
    static func destination(_ name: String, types: [UTType], title: String? = nil) -> URL? {
        if let folder = ProcessInfo.processInfo.environment["HIPPO_EXPORT_DIR"] {
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name)
        }
        let panel = NSSavePanel()
        if let title { panel.title = title }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = types
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
