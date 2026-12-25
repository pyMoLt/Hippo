// Word-level timestamp heads and forced alignment for Cohere Transcribe 2 / Nano.
// Ported from mlx-audio's `cohere_asr_v2/alignment.py` (MIT License, Copyright © 2026 Neywa Labs Inc.),
// itself adapted from the Apache-2.0 Transformers Cohere ASR v2 processor.

import Foundation
import MLX
import MLXNN

// MARK: - Public result types

public struct CohereWordTiming: Sendable, Equatable {
    public let word: String
    public let start: Double
    public let end: Double

    public init(word: String, start: Double, end: Double) {
        self.word = word
        self.start = start
        self.end = end
    }
}

public struct CohereTranscriptionResult: Sendable, Equatable {
    public let text: String
    public let words: [CohereWordTiming]

    public init(text: String, words: [CohereWordTiming] = []) {
        self.text = text
        self.words = words
    }
}

// MARK: - Neural alignment heads (FP32)

final class C2BoundaryBlock: Module, UnaryLayer {
    @ModuleInfo(key: "norm") var norm: GroupNorm
    @ModuleInfo(key: "conv") var conv: Conv1d
    @ModuleInfo(key: "pointwise_conv") var pointwiseConv: Conv1d

    init(dimensions: Int, kernelSize: Int, dilation: Int) {
        _norm.wrappedValue = GroupNorm(groupCount: 1, dimensions: dimensions, eps: 1e-5, affine: true, pytorchCompatible: true)
        _conv.wrappedValue = Conv1d(
            inputChannels: dimensions,
            outputChannels: dimensions,
            kernelSize: kernelSize,
            padding: dilation * (kernelSize / 2),
            dilation: dilation
        )
        _pointwiseConv.wrappedValue = Conv1d(inputChannels: dimensions, outputChannels: dimensions, kernelSize: 1)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        x + pointwiseConv(gelu(conv(norm(x))))
    }
}

final class C2WordBoundaryHead: Module {
    @ModuleInfo(key: "encoder_projection") var encoderProjection: Linear
    @ParameterInfo(key: "subframe_embeddings") var subframeEmbeddings: MLXArray
    @ModuleInfo(key: "mel_projection") var melProjection: Conv1d
    @ModuleInfo(key: "blocks") var blocks: [C2BoundaryBlock]
    @ModuleInfo(key: "classifier") var classifier: Conv1d

    init(encoder: CohereTranscribe2Config.Encoder, alignment: CohereTranscribe2Config.AlignmentHead) {
        let d = alignment.hiddenSize
        _encoderProjection.wrappedValue = Linear(encoder.hiddenSize, d)
        _subframeEmbeddings.wrappedValue = MLXArray.zeros([encoder.subsamplingFactor, d])
        _melProjection.wrappedValue = Conv1d(inputChannels: encoder.numMelBins, outputChannels: d, kernelSize: 5, padding: 2)
        _blocks.wrappedValue = alignment.wordBoundaryDilations.map { rate in
            C2BoundaryBlock(dimensions: d, kernelSize: alignment.kernelSize, dilation: rate)
        }
        _classifier.wrappedValue = Conv1d(inputChannels: d, outputChannels: 2, kernelSize: 1)
    }

    /// Maps encoder hidden states `[1, T_enc, H_enc]` and mel features `[1, T_mel, 128]` (both FP32)
    /// to per-frame start/end boundary logits `[1, T_mel, 2]`.
    func callAsFunction(states: MLXArray, features: MLXArray) -> MLXArray {
        var x = encoderProjection(states).expandedDimensions(axis: 2) + subframeEmbeddings
        x = x.reshaped(x.dim(0), -1, x.dim(3))
        let melFrames = features.dim(1)
        if x.dim(1) < melFrames {
            x = padded(x, widths: [.init((0, 0)), .init((0, melFrames - x.dim(1))), .init((0, 0))])
        }
        x = x[0..., 0 ..< melFrames, 0...] + melProjection(features)
        for block in blocks {
            x = block(x)
        }
        return classifier(x)
    }
}

// MARK: - Forced CTC + boundary DP word aligner

public struct CohereWordAligner: Sendable {
    private static let spmWordStart: Character = "\u{2581}"
    private static let ctcUnknownPiece = "<unk>"
    private static let noSpaceLanguages: Set<String> = ["ja", "zh"]

    let tokenizer: CohereTranscribe2Tokenizer
    public let ctcVocab: [String: Int]

    public init(tokenizer: CohereTranscribe2Tokenizer) {
        self.tokenizer = tokenizer
        var vocab: [String: Int] = [Self.ctcUnknownPiece: 0]
        for id in 0 ..< tokenizer.pieces.count {
            guard !tokenizer.special.contains(id) else { continue }
            let piece = tokenizer.pieces[id]
            let normalized = Self.normalizeCTCPiece(piece)
            if !normalized.isEmpty, vocab[normalized] == nil {
                vocab[normalized] = vocab.count
            }
        }
        self.ctcVocab = vocab
    }

    /// Prepares word groups and flattened CTC target labels for a transcript chunk.
    func prepareWordLabels(text: String, language: String?) -> (words: [(word: String, labelCount: Int)], labels: [Int]) {
        let effectiveLanguage = Self.effectiveLanguage(language: language, text: text)
        let pieces = tokenizer.encode(text)
        let groups = Self.groupWordPieces(pieces, language: effectiveLanguage)

        var wordEntries: [(word: String, labelCount: Int)] = []
        var allLabels: [Int] = []
        for group in groups {
            let tokenIDs = group.compactMap { tokenizer.ids[$0] }
            let word = tokenizer.decodeRaw(tokenIDs).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = Self.normalizeCTCText(word, keepSpaces: true, language: effectiveLanguage)
            var labels: [Int] = []
            if !normalized.isEmpty {
                for rawPiece in tokenizer.encode(normalized) {
                    let ctcPiece = rawPiece == Self.ctcUnknownPiece ? Self.ctcUnknownPiece : Self.normalizeCTCPiece(rawPiece)
                    if let label = ctcVocab[ctcPiece] {
                        labels.append(label)
                    } else if !ctcPiece.isEmpty {
                        labels.append(0)  // fallback to <unk> if rare unseen piece
                    }
                }
            }
            if !labels.isEmpty {
                wordEntries.append((word, labels.count))
                allLabels.append(contentsOf: labels)
            }
        }
        return (wordEntries, allLabels)
    }

    /// Runs Viterbi CTC forced alignment + 10 ms boundary DP.
    /// `ctcLogits` has shape `[1, T_enc, V_ctc]` and `boundaryLogits` has shape `[1, length, 2]`.
    func align(
        text: String,
        language: String?,
        ctcLogits: MLXArray,
        boundaryLogits: MLXArray,
        melFrameCount: Int,
        offsetSeconds: Double = 0.0
    ) -> [CohereWordTiming] {
        guard melFrameCount > 0 else { return [] }
        let (wordEntries, labels) = prepareWordLabels(text: text, language: language)
        guard !labels.isEmpty else { return [] }

        let blank = ctcVocab.count
        guard ctcLogits.dim(2) == blank + 1 else { return [] }

        let encFrames = min(ctcLogits.dim(1), (melFrameCount + 7) / 8)
        guard encFrames > 0 else { return [] }

        // Build CTC state targets [blank, l0, blank, l1, ..., blank] and gather only those
        // columns on GPU before transferring to CPU (~50-100x smaller than the full 14,965-wide tensor).
        let states = 2 * labels.count + 1
        var targets = [Int32](repeating: Int32(blank), count: states)
        for (i, label) in labels.enumerated() {
            targets[2 * i + 1] = Int32(label)
        }
        let targetIndices = MLXArray(targets)
        let gatheredCTC = ctcLogits[0, 0 ..< encFrames, 0...].take(targetIndices, axis: 1).asType(.float32)
        let slicedBoundary = boundaryLogits[0, 0 ..< min(boundaryLogits.dim(1), melFrameCount), 0...].asType(.float32)
        eval(gatheredCTC, slicedBoundary)

        let ctcFlat = gatheredCTC.asArray(Float.self)
        let boundaryFlat = slicedBoundary.asArray(Float.self)
        let boundaryFrames = slicedBoundary.dim(0)
        guard boundaryFrames > 0 else { return [] }

        guard let spans = Self.ctcSpans(gatheredLogits: ctcFlat, frames: encFrames, targets: targets, blank: Int32(blank)) else {
            return []
        }

        var anchors: [(Double, Double)] = []
        anchors.reserveCapacity(wordEntries.count)
        var cursor = 0
        for entry in wordEntries {
            let firstSpan = spans[cursor]
            let lastSpan = spans[cursor + entry.labelCount - 1]
            cursor += entry.labelCount
            anchors.append((Double(firstSpan.0 * 8), Double(lastSpan.1 * 8)))
        }

        // logSigmoid(x) = -logaddexp(0, -x), padded with one final duplicate frame as in alignment.py
        var startScores = [Double](repeating: 0, count: boundaryFrames + 1)
        var endScores = [Double](repeating: 0, count: boundaryFrames + 1)
        for i in 0 ..< boundaryFrames {
            startScores[i] = Self.logSigmoid(Double(boundaryFlat[2 * i]))
            endScores[i] = Self.logSigmoid(Double(boundaryFlat[2 * i + 1]))
        }
        startScores[boundaryFrames] = startScores[boundaryFrames - 1]
        endScores[boundaryFrames] = endScores[boundaryFrames - 1]

        guard let boundaries = Self.placeWordBoundaries(
            startScores: startScores,
            endScores: endScores,
            anchors: anchors,
            window: 48,
            penalty: 0.05,
            minDuration: 6
        ) else {
            // Fall back cleanly to coarse CTC anchors if tight boundary DP is infeasible.
            return zip(wordEntries, anchors).map { entry, anchor in
                CohereWordTiming(
                    word: entry.word,
                    start: Self.roundMillis(offsetSeconds + anchor.0 * 0.01),
                    end: Self.roundMillis(offsetSeconds + anchor.1 * 0.01)
                )
            }
        }

        return zip(wordEntries, boundaries).map { entry, bounds in
            CohereWordTiming(
                word: entry.word,
                start: Self.roundMillis(offsetSeconds + Double(bounds.0) * 0.01),
                end: Self.roundMillis(offsetSeconds + Double(bounds.1) * 0.01)
            )
        }
    }

    // MARK: - Viterbi CTC alignment

    static func ctcSpans(gatheredLogits: [Float], frames: Int, targets: [Int32], blank: Int32) -> [(Int, Int)]? {
        let states = targets.count
        guard frames > 0, states >= 3 else { return nil }

        var previous = [Double](repeating: -.infinity, count: states)
        previous[0] = Double(gatheredLogits[0])
        previous[1] = Double(gatheredLogits[1])

        var skip = [Bool](repeating: false, count: states)
        for s in 2 ..< states {
            skip[s] = targets[s] != blank && targets[s] != targets[s - 2]
        }

        var back = [UInt8](repeating: 0, count: frames * states)
        var current = [Double](repeating: -.infinity, count: states)

        for frame in 1 ..< frames {
            let rowOffset = frame * states
            for s in 0 ..< states {
                var bestVal = previous[s]
                var bestStep: UInt8 = 0
                if s >= 1 {
                    let v1 = previous[s - 1]
                    if v1 > bestVal {
                        bestVal = v1
                        bestStep = 1
                    }
                }
                if s >= 2, skip[s] {
                    let v2 = previous[s - 2]
                    if v2 > bestVal {
                        bestVal = v2
                        bestStep = 2
                    }
                }
                back[rowOffset + s] = bestStep
                current[s] = bestVal + Double(gatheredLogits[rowOffset + s])
            }
            swap(&previous, &current)
        }

        var state = previous[states - 1] >= previous[states - 2] ? (states - 1) : (states - 2)
        guard previous[state].isFinite else { return nil }

        var path = [Int](repeating: 0, count: frames)
        for frame in stride(from: frames - 1, through: 0, by: -1) {
            path[frame] = state
            state -= Int(back[frame * states + state])
        }

        let labelCount = (states - 1) / 2
        var firstIdx = [Int](repeating: -1, count: labelCount)
        var lastIdx = [Int](repeating: -1, count: labelCount)
        for frame in 0 ..< frames {
            let st = path[frame]
            if st & 1 == 1 {
                let idx = (st - 1) >> 1
                if firstIdx[idx] == -1 { firstIdx[idx] = frame }
                lastIdx[idx] = frame
            }
        }
        var spans: [(Int, Int)] = []
        spans.reserveCapacity(labelCount)
        for i in 0 ..< labelCount {
            guard firstIdx[i] >= 0 else { return nil }
            spans.append((firstIdx[i], lastIdx[i] + 1))
        }
        return spans
    }

    // MARK: - Word boundary DP

    static func placeWordBoundaries(
        startScores: [Double],
        endScores: [Double],
        anchors: [(Double, Double)],
        window: Double,
        penalty: Double,
        minDuration: Int
    ) -> [(Int, Int)]? {
        guard !anchors.isEmpty else { return [] }
        let numPositions = startScores.count
        let unreachable = -1e18

        var previousStart = 0
        var previousCount = 0
        var previousBest: [Double] = []
        var previousBestIndex: [Int] = []
        var hasPrevious = false

        var backStarts = [Int](repeating: 0, count: 2 * anchors.count)
        var backIndices = [[Int]](repeating: [], count: 2 * anchors.count)
        var lastValues: [Double] = []

        for boundary in 0 ..< (2 * anchors.count) {
            let pair = anchors[boundary / 2]
            let isEnd = (boundary % 2) == 1
            let anchor = isEnd ? pair.1 : pair.0
            let low = max(0, Int(floor(anchor - window)))
            let high = min(numPositions - 1, Int(ceil(anchor + window)))
            guard low <= high else { return nil }
            let count = high - low + 1
            let scoreTrack = isEnd ? endScores : startScores

            var values = [Double](repeating: unreachable, count: count)
            var maxVal = unreachable
            if !hasPrevious {
                for j in 0 ..< count {
                    let pos = low + j
                    let v = scoreTrack[pos] - penalty * abs(Double(pos) - anchor)
                    values[j] = v
                    if v > maxVal { maxVal = v }
                }
            } else {
                let gap = isEnd ? minDuration : 0
                var bp = [Int](repeating: 0, count: count)
                for j in 0 ..< count {
                    let pos = low + j
                    let latest = min(pos - gap, previousStart + previousCount - 1) - previousStart
                    if latest >= 0 {
                        let bestPrev = previousBest[latest]
                        if bestPrev > unreachable / 2 {
                            let s = scoreTrack[pos] - penalty * abs(Double(pos) - anchor)
                            let v = s + bestPrev
                            values[j] = v
                            bp[j] = previousBestIndex[latest]
                            if v > maxVal { maxVal = v }
                        }
                    }
                }
                backStarts[boundary] = previousStart
                backIndices[boundary] = bp
            }

            guard maxVal > unreachable / 2 else { return nil }

            previousStart = low
            previousCount = count
            lastValues = values
            hasPrevious = true

            // Running maximum; ties keep the latest index (matching alignment.py).
            previousBest = [Double](repeating: unreachable, count: count)
            previousBestIndex = [Int](repeating: 0, count: count)
            var runMax = -Double.infinity
            var runIdx = 0
            for j in 0 ..< count {
                if values[j] >= runMax {
                    runMax = values[j]
                    runIdx = j
                }
                previousBest[j] = runMax
                previousBestIndex[j] = runIdx
            }
        }

        // Argmax of final boundary (first max, matching np.argmax)
        var bestFinalIdx = 0
        var bestFinalVal = lastValues[0]
        for j in 1 ..< lastValues.count {
            if lastValues[j] > bestFinalVal {
                bestFinalVal = lastValues[j]
                bestFinalIdx = j
            }
        }

        var position = previousStart + bestFinalIdx
        var path = [Int](repeating: 0, count: 2 * anchors.count)
        path[2 * anchors.count - 1] = position
        var windowStart = previousStart
        for boundary in stride(from: 2 * anchors.count - 1, through: 1, by: -1) {
            let bpStart = backStarts[boundary]
            let idx = backIndices[boundary][position - windowStart]
            position = bpStart + idx
            windowStart = bpStart
            path[boundary - 1] = position
        }

        return (0 ..< anchors.count).map { (path[2 * $0], path[2 * $0 + 1]) }
    }

    // MARK: - Text & piece normalization (matching alignment.py)

    static func normalizeCTCText(_ text: String, keepSpaces: Bool = true, language: String? = nil) -> String {
        let keep = keepSpaces && !noSpaceLanguages.contains(language ?? "")
        let nfkc = text.precomposedStringWithCompatibilityMapping
        let scalars = Array(nfkc.unicodeScalars)
        var output = ""
        output.reserveCapacity(scalars.count)
        var lastWasSpace = false

        for (index, scalar) in scalars.enumerated() {
            if scalar.properties.isWhitespace {
                if keep, !output.isEmpty, !lastWasSpace {
                    output.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            lastWasSpace = false
            let category = scalar.properties.generalCategory
            switch category {
            case .control, .format, .surrogate, .privateUse, .unassigned:
                continue
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                let betweenDigits: Bool = index > 0 && index < scalars.count - 1
                    && isUnicodeDigit(scalars[index - 1])
                    && isUnicodeDigit(scalars[index + 1])
                if (scalar == "." || scalar == "\u{066B}") && (betweenDigits || !keep) {
                    output.append(".")
                }
                continue
            default:
                output.append(casefoldScalar(scalar))
            }
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return keep ? trimmed : trimmed.replacingOccurrences(of: " ", with: "")
    }

    static func normalizeCTCPiece(_ piece: String) -> String {
        if isByteFallbackPiece(piece) { return piece }
        let hasPrefix = piece.first == spmWordStart
        let bodySource = hasPrefix ? String(piece.dropFirst()) : piece
        let body = normalizeCTCText(bodySource, keepSpaces: false)
        guard !body.isEmpty else { return "" }
        return hasPrefix ? "\(spmWordStart)\(body)" : body
    }

    static func groupWordPieces(_ pieces: [String], language: String?) -> [[String]] {
        if noSpaceLanguages.contains(language ?? "") {
            return pieces.map { [$0] }
        }
        var words: [[String]] = []
        for piece in pieces {
            if !words.isEmpty, piece.first != spmWordStart {
                words[words.count - 1].append(piece)
            } else {
                words.append([piece])
            }
        }
        return words
    }

    private static func effectiveLanguage(language: String?, text: String) -> String? {
        if let language, !language.isEmpty, language != "auto" { return language }
        return isChineseOrJapaneseScript(text) ? "zh" : language
    }

    private static func isChineseOrJapaneseScript(_ text: String) -> Bool {
        var totalLetters = 0
        var cjkCount = 0
        for scalar in text.unicodeScalars {
            let cat = scalar.properties.generalCategory
            switch cat {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                totalLetters += 1
                if isChineseOrJapaneseScalar(scalar.value) { cjkCount += 1 }
            default:
                break
            }
        }
        return 2 * cjkCount > totalLetters
    }

    private static func isChineseOrJapaneseScalar(_ v: UInt32) -> Bool {
        (0x4E00 ... 0x9FFF).contains(v)
            || (0x3400 ... 0x4DBF).contains(v)
            || (0x20000 ... 0x2A6DF).contains(v)
            || (0x2A700 ... 0x2B73F).contains(v)
            || (0x2B740 ... 0x2B81F).contains(v)
            || (0x2B820 ... 0x2CEAF).contains(v)
            || (0xF900 ... 0xFAFF).contains(v)
            || (0x2F800 ... 0x2FA1F).contains(v)
            || (0x3040 ... 0x30FF).contains(v)
            || (0x31F0 ... 0x31FF).contains(v)
            || (0xFF66 ... 0xFF9F).contains(v)
    }

    private static func isUnicodeDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.numericType == .decimal || scalar.properties.numericType == .digit
    }

    private static func isByteFallbackPiece(_ piece: String) -> Bool {
        guard piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">") else { return false }
        return UInt8(piece.dropFirst(3).prefix(2), radix: 16) != nil
    }

    /// Full Unicode case folding matching Python `str.casefold()` for Cohere's 14 languages.
    private static func casefoldScalar(_ scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 0x00DF, 0x1E9E: return "ss"      // ß, ẞ
        case 0x03C2: return "\u{03C3}"        // final Greek sigma ς → σ
        case 0x0130: return "i\u{0307}"       // Latin İ
        case 0x00B5: return "\u{03BC}"        // micro sign µ → μ
        default: return String(scalar).lowercased()
        }
    }

    private static func logSigmoid(_ x: Double) -> Double {
        x >= 0 ? -log1p(exp(-x)) : x - log1p(exp(x))
    }

    private static func roundMillis(_ seconds: Double) -> Double {
        (seconds * 1_000).rounded() / 1_000
    }
}
