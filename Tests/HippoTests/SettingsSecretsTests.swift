import CryptoKit
import Foundation
import Testing
@testable import HippoCore

@Suite("Keys are encrypted in the settings file")
struct SettingsSecretsTests {
    /// Stands for the chip of one Mac: opens only what it has sealed itself.
    final class Mac: @unchecked Sendable {
        let name: String; var works = true; var sealed = 0
        init(_ name: String) { self.name = name }
        var box: TextSeal {
            TextSeal(seal: { guard self.works else { return nil }; self.sealed += 1; return "\(self.name)/\(self.sealed)/" + Data($0.utf8).base64EncodedString() },
                     open: { text in
                         let parts = text.split(separator: "/", maxSplits: 2).map(String.init)
                         guard self.works, parts.count == 3, parts[0] == self.name, let data = Data(base64Encoded: parts[2]) else { return nil }
                         return String(decoding: data, as: UTF8.self)
                     })
        }
    }

    private func settings(_ key: String, token: String = "") -> HippoSettings {
        var settings = HippoSettings()
        settings.llmProfiles = [.defaultLocal(model: "a"), LLMServerProfile(id: "r", name: "Uni", preset: .customOpenAI, endpointURL: "https://x/v1", apiKey: key, model: "b", isRemote: true)]
        settings.activeLLMProfileID = "r"
        settings.llmApiKey = key
        settings.huggingFaceToken = token
        return settings
    }

    private func json(_ settings: HippoSettings) throws -> Data { try JSONEncoder().encode(settings) }
    private func next(_ settings: HippoSettings) throws -> HippoSettings { try JSONDecoder().decode(HippoSettings.self, from: json(settings)) }

    @Test("The next start has the keys again, the file never shows them, the public default stays readable")
    func roundTrip() throws {
        let mac = Mac("A"), original = settings("sk-geheim-123", token: "hf_geheim")
        let hidden = SettingsSecrets(box: mac.box).hiding(original)
        #expect(try !String(decoding: json(hidden), as: UTF8.self).contains("geheim"))
        #expect(hidden.llmProfiles[0].apiKey == "admin")
        #expect(SettingsSecrets.hasPlainSecrets(original) && !SettingsSecrets.hasPlainSecrets(hidden) && !SettingsSecrets.hasPlainSecrets(HippoSettings()))
        #expect(SettingsSecrets(box: mac.box).revealing(try next(hidden)) == original)
    }

    @Test("Saving another setting does not encrypt again, a changed key does")
    func stable() throws {
        let mac = Mac("A"), secrets = SettingsSecrets(box: mac.box)
        let first = secrets.hiding(settings("eins-1"))
        #expect(secrets.hiding(settings("eins-1")) == first && mac.sealed == 1)
        // Also after the next start.
        let later = SettingsSecrets(box: mac.box)
        #expect(later.hiding(later.revealing(first)) == first && mac.sealed == 1)
        #expect(later.hiding(settings("zwei-2")) != first && mac.sealed == 2)
        #expect(later.hiding(settings("")).llmApiKey.isEmpty)
    }

    @Test("On another Mac the key is missing, but it is never sent and never lost")
    func anotherMac() throws {
        let a = Mac("A"), b = Mac("B"), original = settings("sk-geheim-123", token: "hf_geheim")
        let file = SettingsSecrets(box: a.box).hiding(original)
        let other = SettingsSecrets(box: b.box), shown = other.revealing(file)
        #expect(shown.llmProfiles[1].usableApiKey.isEmpty && shown.llmProfiles[1].hasUnreadableKey && !shown.llmProfiles[1].hasSecretKey)
        #expect(shown.usableHuggingFaceToken(environment: [:]) == nil)
        #expect(other.hiding(shown) == file)
        #expect(SettingsSecrets(box: a.box).revealing(file) == original)
        // Entered again there, it works there.
        var again = shown; again.llmProfiles[1].usableApiKey = "neu-9"
        #expect(SettingsSecrets(box: b.box).revealing(other.hiding(again)).llmProfiles[1].apiKey == "neu-9")
    }

    @Test("Without a security chip everything stays as it was")
    func noChip() {
        let mac = Mac("A"); mac.works = false
        #expect(SettingsSecrets(box: mac.box).hiding(settings("sk-geheim-123")) == settings("sk-geheim-123"))
    }

    @Test("The chip of this Mac: right again after a restart, different each time, unreadable if changed", .enabled(if: SecureEnclave.isAvailable))
    func chip() throws {
        let text = "sk-Probe \"mit\" $onder'zeichen ü 42"
        let sealed = try #require(TextSeal.thisMac.seal(text)), second = try #require(TextSeal.thisMac.seal(text))
        #expect(sealed != second && !sealed.contains("Probe"))
        #expect(TextSeal.thisMac.open(sealed) == text && TextSeal.thisMac.open(second) == text)
        // Another chip key, a changed text, rubbish.
        let parts = sealed.split(separator: ".").map(String.init)
        let foreign = try SecureEnclave.P256.KeyAgreement.PrivateKey().dataRepresentation.base64EncodedString()
        #expect(TextSeal.thisMac.open([foreign, parts[1], parts[2]].joined(separator: ".")) == nil)
        #expect(TextSeal.thisMac.open([parts[0], parts[1], Data("x".utf8).base64EncodedString()].joined(separator: ".")) == nil)
        #expect(TextSeal.thisMac.open("Unsinn") == nil)

        let original = settings("sk-geheim-123", token: "hf_geheim")
        #expect(SettingsSecrets().revealing(try next(SettingsSecrets().hiding(original))) == original)
    }
}
