import Foundation
import MLX

public struct WhisperMLXWord: Sendable, Equatable {
    public let word: String
    public let start: Double
    public let end: Double
    public let probability: Float
}

/// Word timestamps as in `whisper.timing`: cross-attention of the alignment heads,
/// softmax, z-normalisation over tokens, 7-wide median filter, DTW, word grouping,
/// punctuation merging.
enum WhisperMLXAlignment {
    static let tokensPerSecond = 50.0

    /// `crossQK`: per decoder layer `[1, heads, tokens, 1500]` scores of the forced
    /// pass over `[sot, lang, transcribe, notimestamps, text…, eot]`.
    static func words(
        textTokens: [Int], crossQK: [MLXArray], logits: MLXArray, alignmentHeads: [(Int, Int)],
        contentFrames: Int, tokenizer: WhisperMLXTokenizer, language: String?, startLength: Int
    ) -> [WhisperMLXWord] {
        guard !textTokens.isEmpty, !alignmentHeads.isEmpty else { return [] }
        let audioFrames = max(1, min(contentFrames / 2, crossQK[0].dim(3)))
        // Probabilities of the text tokens (positions after the start sequence).
        // `startLength` tokens precede the text; the last of them predicts the first text token.
        let sotLength = startLength - 1
        let textLogits = logits[0, sotLength ..< (sotLength + textTokens.count), 0 ..< tokenizer.eot].asType(.float32)
        let probs = softmax(textLogits, axis: -1)
        let picked = takeAlong(probs, MLXArray(textTokens.map(Int32.init)).expandedDimensions(axis: 1), axis: 1).squeezed(axis: 1)
        var weights = stacked(alignmentHeads.map { crossQK[$0.0][0, $0.1] })[0..., 0..., 0 ..< audioFrames]
        weights = softmax(weights.asType(.float32), axis: -1)
        let mean = weights.mean(axis: -2, keepDims: true)
        let std = sqrt(weights.variance(axis: -2, keepDims: true))
        weights = (weights - mean) / std
        eval(weights, picked)
        let heads = weights.dim(0), tokens = weights.dim(1)
        let raw = weights.asArray(Float.self)
        let probabilities = picked.asArray(Float.self)
        // Median filter per head and token row, then mean over heads.
        var matrix = [Float](repeating: 0, count: tokens * audioFrames)
        for head in 0 ..< heads {
            for token in 0 ..< tokens {
                let base = (head * tokens + token) * audioFrames
                let filtered = medianFilter(Array(raw[base ..< base + audioFrames]), width: 7)
                for frame in 0 ..< audioFrames { matrix[token * audioFrames + frame] += filtered[frame] / Float(heads) }
            }
        }
        // Rows from the no-timestamps position up to (excluding) the eot position.
        let firstRow = sotLength
        let rows = textTokens.count + 1
        guard firstRow + rows <= tokens else { return [] }
        var cost = [Float](repeating: 0, count: rows * audioFrames)
        for row in 0 ..< rows {
            for frame in 0 ..< audioFrames { cost[row * audioFrames + frame] = -matrix[(firstRow + row) * audioFrames + frame] }
        }
        let (textIndices, timeIndices) = dtw(cost, rows: rows, columns: audioFrames)

        let words = tokenizer.splitToWords(textTokens + [tokenizer.eot], language: language)
        guard words.count > 1 else { return [] }
        var boundaries = [0]
        for word in words.dropLast() { boundaries.append(boundaries.last! + word.tokens.count) }
        var jumpTimes: [Double] = []
        for index in textIndices.indices {
            let jump = index == 0 || textIndices[index] != textIndices[index - 1]
            if jump { jumpTimes.append(Double(timeIndices[index]) / tokensPerSecond) }
        }
        var result: [WhisperMLXWord] = []
        for index in 0 ..< (words.count - 1) {
            let from = boundaries[index], to = boundaries[index + 1]
            guard from < jumpTimes.count, to < jumpTimes.count else { break }
            let slice = probabilities[min(from, probabilities.count) ..< min(to, probabilities.count)]
            let probability = slice.isEmpty ? 0 : slice.reduce(0, +) / Float(slice.count)
            result.append(WhisperMLXWord(word: words[index].text, start: jumpTimes[from], end: jumpTimes[to], probability: probability))
        }
        return mergePunctuation(result)
    }

    /// `np.pad(mode="reflect")` + sliding median, as `whisper.timing.median_filter`.
    static func medianFilter(_ values: [Float], width: Int) -> [Float] {
        let pad = width / 2
        guard values.count > pad else { return values }
        let padded = (1 ... pad).reversed().map { values[$0] } + values + (1 ... pad).map { values[values.count - 1 - $0] }
        var result = [Float](repeating: 0, count: values.count)
        var window = [Float](repeating: 0, count: width)
        for index in 0 ..< values.count {
            for offset in 0 ..< width { window[offset] = padded[index + offset] }
            window.sort()
            result[index] = window[pad]
        }
        return result
    }

    /// `whisper.timing.dtw_cpu` + `backtrace`.
    static func dtw(_ x: [Float], rows n: Int, columns m: Int) -> ([Int], [Int]) {
        var cost = [Float](repeating: .infinity, count: (n + 1) * (m + 1))
        var trace = [Int8](repeating: -1, count: (n + 1) * (m + 1))
        cost[0] = 0
        for j in 1 ... m {
            for i in 1 ... n {
                let c0 = cost[(i - 1) * (m + 1) + j - 1]
                let c1 = cost[(i - 1) * (m + 1) + j]
                let c2 = cost[i * (m + 1) + j - 1]
                let (c, t): (Float, Int8) = (c0 < c1 && c0 < c2) ? (c0, 0) : (c1 < c0 && c1 < c2) ? (c1, 1) : (c2, 2)
                cost[i * (m + 1) + j] = x[(i - 1) * m + j - 1] + c
                trace[i * (m + 1) + j] = t
            }
        }
        for j in 0 ... m { trace[j] = 2 }
        for i in 0 ... n { trace[i * (m + 1)] = 1 }
        var i = n, j = m
        var path: [(Int, Int)] = []
        while i > 0 || j > 0 {
            path.append((i - 1, j - 1))
            switch trace[i * (m + 1) + j] {
            case 0: i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }
        path.reverse()
        return (path.map(\.0), path.map(\.1))
    }

    /// `merge_punctuations` with Whisper's default sets (Python substring tests kept).
    static func mergePunctuation(_ words: [WhisperMLXWord]) -> [WhisperMLXWord] {
        let prepended = #""'“¿([{-"#
        let appended = #""'.。,，!！?？:：”)]}、"#
        var items = words
        func setWord(_ index: Int, _ text: String) {
            let w = items[index]
            items[index] = WhisperMLXWord(word: text, start: w.start, end: w.end, probability: w.probability)
        }
        var i = items.count - 2, j = items.count - 1
        while i >= 0 {
            let previous = items[i].word
            let stripped = previous.trimmingCharacters(in: .whitespacesAndNewlines)
            if previous.hasPrefix(" "), stripped.isEmpty || prepended.contains(stripped) {
                setWord(j, previous + items[j].word)
                setWord(i, "")
            } else {
                j = i
            }
            i -= 1
        }
        i = 0
        j = 1
        while j < items.count {
            let following = items[j].word
            if !items[i].word.hasSuffix(" "), following.isEmpty || appended.contains(following) {
                setWord(i, items[i].word + following)
                setWord(j, "")
            } else {
                i = j
            }
            j += 1
        }
        return items.filter { !$0.word.isEmpty }
    }
}
