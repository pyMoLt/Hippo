import Foundation

/// OpenAI Whisper multilingual tokenizer from `multilingual.tiktoken` (byte-level
/// BPE ranks), with the large-v3 special tokens (100 languages). Decoding is exact;
/// encoding covers single pre-tokenized pieces, which is all the decoder needs
/// (suppressed symbols).
public final class WhisperMLXTokenizer: @unchecked Sendable {
    /// Language codes in token order (`whisper.tokenizer.LANGUAGES`).
    public static let languages = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca", "nl", "ar", "sv", "it", "id", "hi", "fi", "vi",
        "he", "uk", "el", "ms", "cs", "ro", "da", "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la", "mi", "ml", "cy", "sk",
        "te", "fa", "lv", "bn", "sr", "az", "sl", "kn", "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs", "kk", "sq", "sw",
        "gl", "mr", "pa", "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be", "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo",
        "ht", "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln", "ha", "ba", "jw", "su", "yue",
    ]

    private let tokens: [Data]
    private let ranks: [Data: Int]

    public let eot: Int
    public let sot: Int
    public let translate: Int
    public let transcribe: Int
    public let startOfLM: Int
    public let startOfPrev: Int
    public let noSpeech: Int
    public let noTimestamps: Int
    public let timestampBegin: Int

    public init(tiktokenFile: URL, vocabularySize: Int) throws {
        let text = try String(contentsOf: tiktokenFile, encoding: .utf8)
        var pairs: [(Data, Int)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            // Python's b64decode("=") is b"" (the file's last rank); Foundation returns nil.
            let encoded = String(parts.first ?? "")
            guard parts.count == 2, let rank = Int(parts[1]),
                  let bytes = encoded.allSatisfy({ $0 == "=" }) ? Data() : Data(base64Encoded: encoded) else {
                throw WhisperMLXError.incompatibleCheckpoint("malformed tokenizer line")
            }
            pairs.append((bytes, rank))
        }
        pairs.sort { $0.1 < $1.1 }
        guard pairs.enumerated().allSatisfy({ $0.offset == $0.element.1 }) else {
            throw WhisperMLXError.incompatibleCheckpoint("tokenizer ranks are not contiguous")
        }
        tokens = pairs.map(\.0)
        ranks = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        let base = tokens.count
        eot = base
        sot = base + 1
        let languageCount = Self.languages.count
        translate = sot + 1 + languageCount
        transcribe = translate + 1
        startOfLM = transcribe + 1
        startOfPrev = startOfLM + 1
        noSpeech = startOfPrev + 1
        noTimestamps = noSpeech + 1
        timestampBegin = noTimestamps + 1
        guard timestampBegin + 1_501 == vocabularySize else {
            throw WhisperMLXError.incompatibleCheckpoint("vocabulary size \(vocabularySize) does not match the large-v3 tokenizer")
        }
    }

    public func languageToken(_ code: String) -> Int? {
        Self.languages.firstIndex(of: code).map { sot + 1 + $0 }
    }

    public var languageTokenRange: Range<Int> { (sot + 1) ..< translate }

    /// `[sot, language, transcribe]`.
    public func startSequence(language: Int) -> [Int] { [sot, language, transcribe] }

    /// Raw bytes of text tokens (special tokens contribute nothing).
    public func bytes(_ ids: [Int]) -> Data {
        var data = Data()
        for id in ids where id >= 0 && id < tokens.count { data.append(tokens[id]) }
        return data
    }

    /// Text of text tokens; invalid UTF-8 becomes U+FFFD as in Python's `errors="replace"`.
    public func decode(_ ids: [Int]) -> String {
        String(decoding: bytes(ids), as: UTF8.self)
    }

    /// Byte-level BPE of one piece (no pre-tokenizer split): repeatedly merge the
    /// adjacent pair whose concatenation has the lowest rank.
    public func encodePiece(_ piece: String) -> [Int] {
        var parts = Array(piece.utf8).map { Data([$0]) }
        guard !parts.isEmpty else { return [] }
        while parts.count > 1 {
            var best: (index: Int, rank: Int)?
            for index in 0 ..< (parts.count - 1) {
                if let rank = ranks[parts[index] + parts[index + 1]], rank < (best?.rank ?? .max) {
                    best = (index, rank)
                }
            }
            guard let best else { break }
            parts[best.index] = parts[best.index] + parts[best.index + 1]
            parts.remove(at: best.index + 1)
        }
        return parts.compactMap { ranks[$0] }
    }

    /// `whisper.tokenizer.non_speech_tokens` plus the special tokens of
    /// `suppress_tokens="-1"`: symbols and music notes the decoder must not emit.
    public lazy var defaultSuppressedTokens: [Int] = {
        var symbols = Array(##""#()*+/:;<=>@[\]^_`{|}~「」『』"##).map(String.init)
        symbols += "<< >> <<< >>> -- --- -( -[ (' (\" (( )) ((( ))) [[ ]] {{ }} ♪♪ ♪♪♪".split(separator: " ").map(String.init)
        let miscellaneous = Set("♩♪♫♬♭♮♯".map(String.init))
        var result: Set<Int> = []
        if let first = self.encodePiece(" -").first { result.insert(first) }
        if let first = self.encodePiece(" '").first { result.insert(first) }
        for symbol in symbols + miscellaneous.sorted() {
            for ids in [self.encodePiece(" " + symbol), self.encodePiece(symbol)] {
                if ids.count == 1 || miscellaneous.contains(symbol), let first = ids.first { result.insert(first) }
            }
        }
        result.formUnion([self.translate, self.sot, self.startOfPrev, self.startOfLM, self.noSpeech])
        return result.sorted()
    }()

    /// Text token ids whose decoded text (without spaces) consists only of `characters`.
    public func tokenIDs(matchingCharacters characters: String) -> [Int] {
        let allowed = CharacterSet(charactersIn: characters)
        return (0 ..< eot).filter { id in
            let piece = decode([id]).trimmingCharacters(in: .whitespaces)
            return !piece.isEmpty && piece.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    /// `split_tokens_on_unicode`: groups tokens until they decode to whole characters.
    func splitOnUnicode(_ ids: [Int]) -> [(text: String, tokens: [Int])] {
        let replacement = "\u{FFFD}"
        let full = Array(decode(ids))
        var result: [(String, [Int])] = []
        var current: [Int] = []
        var offset = 0
        for id in ids {
            current.append(id)
            let decoded = decode(current)
            let chars = Array(decoded)
            if let index = chars.firstIndex(of: Character(replacement)) {
                guard offset + index < full.count, full[offset + index] == Character(replacement) else { continue }
            }
            result.append((decoded, current))
            current = []
            offset += chars.count
        }
        return result
    }

    /// `split_to_word_tokens`: words start at a space, a special token or punctuation.
    /// Languages written without spaces split on characters instead.
    func splitToWords(_ ids: [Int], language: String?) -> [(text: String, tokens: [Int])] {
        let pieces = splitOnUnicode(ids)
        if ["zh", "ja", "th", "lo", "my", "yue"].contains(language ?? "") { return pieces }
        // Python: `subword.strip() in string.punctuation` (a substring test; "" counts).
        let punctuation = ##"!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~"##
        var words: [(String, [Int])] = []
        for (text, tokens) in pieces {
            let special = (tokens.first ?? 0) >= eot
            let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPunctuation = stripped.isEmpty || punctuation.contains(stripped)
            if special || text.hasPrefix(" ") || isPunctuation || words.isEmpty {
                words.append((text, tokens))
            } else {
                words[words.count - 1].0 += text
                words[words.count - 1].1 += tokens
            }
        }
        return words
    }
}
