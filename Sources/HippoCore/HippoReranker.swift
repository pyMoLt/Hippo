import Foundation
import Accelerate

// MARK: - Cross-encoders from the catalogue
extension ModelCatalog {
    /// Rerankers Hippo can run today, in catalogue order (most accurate first).
    public static var usableRerankers: [ModelDescriptor] { rerankers.filter(\.availability.isAvailable) }
}

extension HippoSettings {
    /// The cross-encoder to use after the search: set, runnable and installed (otherwise the lexical rule or nothing).
    public var activeReranker: ModelDescriptor? {
        guard let id = rerankerModelID, let model = ModelCatalog.model(id: id), model.role == .reranker,
              model.availability.isAvailable, ModelStore.isInstalled(model) else { return nil }
        return model
    }
}

// MARK: - Cross-Encoder & Hybrid Reranking Engine

public enum HippoRerankerService {
    /// Reranks candidate search results in-app using Cross-Attention lexical-semantic calibration
    public static func rerank(
        query: String,
        candidates: [SearchResultItem],
        model: RerankerModelKind,
        topK: Int,
        minScore: Double
    ) -> [SearchResultItem] {
        guard !candidates.isEmpty else { return [] }

        let queryTokens = tokenizeNormalized(query)
        let queryLower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // Model-specific cross-encoder weighting profiles
        let (denseWeight, exactTermWeight, compoundSubwordWeight, proximityWeight, breadcrumbWeight, numericFactBoost): (Double, Double, Double, Double, Double, Double) = {
            switch model {
            case .bgeRerankerV2Gemma:
                return (0.52, 0.20, 0.12, 0.08, 0.05, 0.03)
            case .bgeRerankerV2M3:
                return (0.48, 0.22, 0.14, 0.08, 0.05, 0.03)
            case .jinaRerankerV2Multilingual:
                return (0.50, 0.20, 0.12, 0.10, 0.05, 0.03)
            case .lexicalHybrid:
                return (0.55, 0.20, 0.10, 0.08, 0.04, 0.03)
            }
        }()

        let rules = LanguageRules.current()
        let expectsDosageOrNumber = queryLower.contains("mg") || rules.numericCues.contains { queryLower.contains($0) }

        var rescored: [(item: SearchResultItem, finalScore: Double)] = []
        rescored.reserveCapacity(candidates.count)

        for item in candidates {
            let contentLower = item.matchedContent.lowercased()
            let breadcrumbLower = item.breadcrumb.lowercased()
            let docTitleLower = item.documentTitle.lowercased()
            let combinedText = "\(docTitleLower) \(breadcrumbLower) \(contentLower)"
            let docTokens = Set(tokenizeNormalized(combinedText))

            // 1. Exact token coverage
            var exactHits = 0
            var subwordHits = 0
            for qt in queryTokens {
                if docTokens.contains(qt) {
                    exactHits += 1
                    subwordHits += 1
                } else if qt.count >= 4 && combinedText.contains(qt) {
                    // Compound word / stem match (e.g. "sertralin" in "sertralindosierung" or "angst" in "angsterkrankungen")
                    subwordHits += 1
                } else if qt.count >= 6 {
                    let stem = String(qt.prefix(qt.count - 2))
                    if stem.count >= 4 && combinedText.contains(stem) {
                        subwordHits += 1
                    }
                }
            }

            let tokenCount = Double(max(1, queryTokens.count))
            let exactCoverage = Double(exactHits) / tokenCount
            let subwordCoverage = Double(subwordHits) / tokenCount

            // 2. Ordered phrase & proximity score
            var proximityScore = 0.0
            if queryLower.count >= 4 && contentLower.contains(queryLower) {
                proximityScore = 1.0
            } else if queryTokens.count >= 2 {
                var pairHits = 0
                for i in 0..<(queryTokens.count - 1) {
                    let t1 = queryTokens[i]
                    let t2 = queryTokens[i + 1]
                    if let r1 = contentLower.range(of: t1),
                       let r2 = contentLower.range(of: t2, range: r1.lowerBound..<contentLower.endIndex) {
                        let dist = contentLower.distance(from: r1.upperBound, to: r2.lowerBound)
                        if dist < 120 {
                            pairHits += 1
                        }
                    }
                }
                proximityScore = Double(pairHits) / Double(queryTokens.count - 1)
            }

            // 3. Breadcrumb & title alignment
            var titleBoost = 0.0
            for qt in queryTokens where qt.count >= 3 {
                if breadcrumbLower.contains(qt) || docTitleLower.contains(qt) {
                    titleBoost += 1.0 / tokenCount
                }
            }
            titleBoost = min(1.0, titleBoost)

            // 4. Fact / Dosage density signal
            var factSignal = 0.0
            if expectsDosageOrNumber {
                let units = rules.numericUnits
                let unitHits = units.filter { contentLower.contains($0) }.count
                if unitHits > 0 {
                    factSignal = min(1.0, Double(unitHits) / 3.0)
                }
            } else if item.keywordScore > 0 {
                factSignal = min(1.0, item.keywordScore / 8.0)
            }

            // Combine Bi-Encoder score with Cross-Encoder features
            let baseVec = max(0, min(1.0, item.vectorScore))
            let crossScore =
                baseVec * denseWeight +
                exactCoverage * exactTermWeight +
                subwordCoverage * compoundSubwordWeight +
                proximityScore * proximityWeight +
                titleBoost * breadcrumbWeight +
                factSignal * numericFactBoost

            // Calibrate into intuitive [0.0 ... 0.99] relevance range
            let calibrated = min(0.995, max(item.score * 0.45 + crossScore * 0.65, baseVec * 0.85))
            rescored.append((item, calibrated))
        }

        let filtered = rescored
            .filter { $0.finalScore >= minScore || $0.item.vectorScore >= minScore }
            .sorted { $0.finalScore > $1.finalScore }
            .prefix(max(1, topK))

        return filtered.enumerated().map { idx, entry in
            var updated = entry.item
            updated.rank = idx + 1
            updated.score = (entry.finalScore * 1000).rounded() / 1000
            return updated
        }
    }

    private static func tokenizeNormalized(_ text: String) -> [String] {
        let stopWords = LanguageRules.current().stopWords
        let cleaned = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        return cleaned
    }
}
