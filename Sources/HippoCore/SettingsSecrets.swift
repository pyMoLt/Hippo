import CryptoKit
import Foundation
import Security

/// Encrypts a text so that only this Mac can read it again.
struct TextSeal: Sendable {
    var seal: @Sendable (_ text: String) -> String?
    var open: @Sendable (_ sealed: String) -> String?

    /// Uses a private key that never leaves the Secure Enclave of this Mac. Unlike an entry in the keychain it does not depend
    /// on the signature of the app: Hippo is signed without a Developer ID, and macOS would ask for the login password after
    /// every update.
    static let thisMac: TextSeal = {
        let chip = Enclave()
        return TextSeal(seal: { try? chip.seal($0) }, open: { try? chip.open($0) })
    }()

    private final class Enclave: @unchecked Sendable {
        private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
        private static let purpose = Data("Hippo settings".utf8)
        private struct Unreadable: Error {}
        private let lock = NSLock()
        private var key: SecureEnclave.P256.KeyAgreement.PrivateKey?

        /// The key in the form only this chip understands, the one-time key and the encrypted text.
        func seal(_ text: String) throws -> String {
            let key = try lock.withLock {
                if let key { return key }
                guard SecureEnclave.isAvailable,
                      let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)
                else { throw Unreadable() }
                let new = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
                key = new
                return new
            }
            var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: Self.suite, info: Self.purpose)
            let encrypted = try sender.seal(Data(text.utf8))
            return [key.dataRepresentation, sender.encapsulatedKey, encrypted].map { $0.base64EncodedString() }.joined(separator: ".")
        }

        func open(_ sealed: String) throws -> String {
            let parts = sealed.split(separator: ".").compactMap { Data(base64Encoded: String($0)) }
            guard parts.count == 3 else { throw Unreadable() }
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: parts[0])
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.suite, info: Self.purpose, encapsulatedKey: parts[1])
            guard let text = String(data: try recipient.open(parts[2]), encoding: .utf8) else { throw Unreadable() }
            return text
        }
    }
}

/// Keeps the API keys and the Hugging Face token encrypted in `settings.json`. In memory they are plain.
///
/// A secret is encrypted only after it could be read back. On a Mac without a Secure Enclave (a virtual machine) it stays
/// as it is: a key in a file that only the user can read is better than a lost one.
public final class SettingsSecrets: @unchecked Sendable {
    /// Stands before every encrypted value.
    static let marker = "sealed:"

    private let box: TextSeal
    private let lock = NSLock()
    /// Secret → encrypted value, so that saving another setting does not change the lines of the keys.
    private var known: [String: String] = [:]

    init(box: TextSeal = .thisMac) { self.box = box }

    /// True for a value that could not be decrypted, e.g. because the file comes from another Mac.
    public static func isSealed(_ value: String) -> Bool { value.hasPrefix(marker) }

    /// The default keys of local servers ("admin") are printed in their manuals. They stay readable.
    static func isSecret(_ value: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && !isSealed(value) && !LLMProviderPreset.allCases.contains { $0.defaultApiKey == value }
    }

    static func hasPlainSecrets(_ settings: HippoSettings) -> Bool {
        var found = false
        _ = settings.mappingSecrets { found = found || isSecret($0); return $0 }
        return found
    }

    /// For the file.
    func hiding(_ settings: HippoSettings) -> HippoSettings {
        lock.withLock {
            var used: [String: String] = [:]
            let hidden = settings.mappingSecrets { value in
                guard Self.isSecret(value) else { return value }
                if known[value] == nil, let sealed = box.seal(value), box.open(sealed) == value { known[value] = Self.marker + sealed }
                guard let sealed = known[value] else { return value }
                used[value] = sealed
                return sealed
            }
            known = used
            return hidden
        }
    }

    /// From the file. A value that cannot be decrypted stays encrypted and is written back unchanged.
    func revealing(_ settings: HippoSettings) -> HippoSettings {
        lock.withLock {
            var opened: [String: String] = [:]
            return settings.mappingSecrets { value in
                guard Self.isSealed(value) else { return value }
                guard let text = opened[value] ?? box.open(String(value.dropFirst(Self.marker.count))) else { return value }
                opened[value] = text
                known[text] = value
                return text
            }
        }
    }
}

extension HippoSettings {
    func mappingSecrets(_ change: (String) -> String) -> HippoSettings {
        var settings = self
        for i in settings.llmProfiles.indices { settings.llmProfiles[i].apiKey = change(settings.llmProfiles[i].apiKey) }
        settings.llmApiKey = change(settings.llmApiKey)
        settings.huggingFaceToken = change(settings.huggingFaceToken)
        return settings
    }

    /// The token for gated models, else that of the environment (`HF_TOKEN`).
    public func usableHuggingFaceToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let own = SettingsSecrets.isSealed(huggingFaceToken) ? "" : huggingFaceToken
        return [own, environment["HF_TOKEN"] ?? ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    /// For display, e.g. `hf_••••9a2b`.
    public var maskedHuggingFaceToken: String {
        guard let token = usableHuggingFaceToken() else { return "" }
        return token.count <= 8 ? "••••" : "\(token.prefix(3))••••\(token.suffix(4))"
    }
}

extension LLMServerProfile {
    /// The key as it may be shown and sent. Empty if this Mac cannot decrypt it.
    public var usableApiKey: String {
        get { SettingsSecrets.isSealed(apiKey) ? "" : apiKey }
        set { apiKey = newValue }
    }
    public var hasSecretKey: Bool { SettingsSecrets.isSecret(apiKey) }
    public var hasUnreadableKey: Bool { SettingsSecrets.isSealed(apiKey) }
}
