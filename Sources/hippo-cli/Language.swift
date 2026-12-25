import Foundation
import HippoCore

/// The tool speaks the language of the app. `--lang de|en` or `HIPPO_LANG` overrides it, e.g. for scripts.
enum CLILanguage {
    nonisolated(unsafe) private(set) static var isEnglish = true
    static var code: String { isEnglish ? "en" : "de" }

    /// Takes `--lang xx` out of the arguments and settles the language before anything is printed.
    static func settle(_ arguments: [String]) -> [String] {
        var rest = arguments, wanted = ProcessInfo.processInfo.environment["HIPPO_LANG"]
        if let i = rest.firstIndex(of: "--lang") {
            if i + 1 < rest.count { wanted = rest.remove(at: i + 1) }
            rest.remove(at: i)
        }
        let app = enclosingApp
        isEnglish = pick(wanted.map { [$0] } ?? appLanguages(app) + Locale.preferredLanguages)
        // Names that come from the shared code (kinds of documents, scopes) follow.
        if let folder = app?.url(forResource: code, withExtension: "lproj"), let bundle = Bundle(url: folder) { InterfaceText.bundle = bundle }
        return rest
    }

    /// The first language the tool knows; English if there is none.
    static func pick(_ languages: [String]) -> Bool {
        for language in languages.map({ $0.lowercased() }) {
            if language.hasPrefix("de") { return false }
            if language.hasPrefix("en") { return true }
        }
        return true
    }

    /// Set only if the language was chosen in Hippo itself or for Hippo in the system settings.
    private static func appLanguages(_ app: Bundle?) -> [String] {
        guard let id = app?.bundleIdentifier else { return [] }
        return CFPreferencesCopyValue("AppleLanguages" as CFString, id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
    }

    /// The app the tool belongs to, also when it is called through a link in `/usr/local/bin`.
    private static var enclosingApp: Bundle? {
        guard let tool = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? Bundle(url: app) : nil
    }
}

/// Both languages stand side by side, so the tool needs no string table of its own.
func T(_ german: String, _ english: String) -> String { CLILanguage.isEnglish ? english : german }
