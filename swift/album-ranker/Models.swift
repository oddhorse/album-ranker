import Foundation

/// Ways of turning the pick log into a strength per album. All read the same log,
/// so switching never touches your picks. Strengths share one scale (1 = average).
enum RankingModel: String, CaseIterable, Identifiable {
    case bradleyTerry, halfWinTies, davidson, elo

    var id: String { rawValue }

    var name: String {
        switch self {
        case .bradleyTerry: "Bradley-Terry"
        case .halfWinTies: "Bradley-Terry, ties = ½ win"
        case .davidson: "Davidson (models ties)"
        case .elo: "Elo"
        }
    }

    func strengths(for ids: [String], comparisons: [Comparison]) -> [String: Double] {
        switch self {
        case .bradleyTerry: BradleyTerry.strengths(for: ids, comparisons: comparisons)
        case .halfWinTies: BradleyTerry.strengths(for: ids, comparisons: comparisons, tiesAsHalfWins: true)
        case .davidson: Davidson.strengths(for: ids, comparisons: comparisons)
        case .elo: Elo.strengths(for: ids, comparisons: comparisons)
        }
    }
}

/// Bradley-Terry plus a tie parameter ν (Davidson 1970):
///   P(i beats j)       = πi / (πi + πj + ν√(πi·πj))
///   P(i ≈ j, "too similar") = ν√(πi·πj) / (same denominator)
/// "Too similar" is most likely when strengths are equal, so it counts as evidence two albums
/// are close — not that they're equal. ν is fitted from how often you answer "too similar",
/// with a weak prior (¼ of a tie in one game between equal albums) so a few ties can't run it away.
enum Davidson {
    static func strengths(for ids: [String], comparisons: [Comparison],
                          prior: Double = 0.01, maxIterations: Int = 1000) -> [String: Double] {
        let n = ids.count
        guard n > 0 else { return [:] }
        let index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var score = [Double](repeating: prior / 2, count: n)   // wins + half of ties
        var games = [[Int: Double]](repeating: [:], count: n)
        var ties = 0.0
        for c in comparisons {
            guard let a = index[c.placing], let b = index[c.opponent], a != b else { continue }
            switch c.outcome {
            case .placingWins: score[a] += 1
            case .opponentWins: score[b] += 1
            case .tie:
                score[a] += 0.5
                score[b] += 0.5
                ties += 1
            case .skip: continue
            }
            games[a][b, default: 0] += 1
            games[b][a, default: 0] += 1
        }

        // Alternating fixed-point updates: strengths given ν, then ν given strengths.
        var p = [Double](repeating: 1, count: n)
        var nu = 0.5
        for _ in 0..<maxIterations {
            var next = [Double](repeating: 0, count: n)
            for i in 0..<n {
                var denominator = prior * (1 + nu / 2 * (1 / p[i]).squareRoot()) / (p[i] + 1 + nu * p[i].squareRoot())
                for (j, count) in games[i] {
                    let g = (p[i] * p[j]).squareRoot()
                    denominator += count * (1 + nu / 2 * (p[j] / p[i]).squareRoot()) / (p[i] + p[j] + nu * g)
                }
                next[i] = max(score[i] / denominator, 1e-12)
            }
            let scale = exp(next.reduce(0) { $0 + log($1) } / Double(n))
            for i in 0..<n { next[i] /= scale }

            var tieExposure = 1 / (2 + nu)   // the prior's one game between equal albums
            for i in 0..<n {
                for (j, count) in games[i] where i < j {
                    let g = (next[i] * next[j]).squareRoot()
                    tieExposure += count * g / (next[i] + next[j] + nu * g)
                }
            }
            nu = (ties + 0.25) / tieExposure

            var maxChange = 0.0
            for i in 0..<n { maxChange = max(maxChange, abs(next[i] - p[i]) / p[i]) }
            p = next
            if maxChange < 1e-9 { break }
        }
        return Dictionary(zip(ids, p), uniquingKeysWith: { a, _ in a })
    }
}

/// Replays your picks in the order you made them, nudging both ratings after each one
/// (K = 32 points max per pick). "Too similar" counts as a draw; "too different" is ignored.
/// Order-dependent: the same picks in a different order give different ratings.
/// Converted to strength as 10^(rating/400) so it shares the Bradley-Terry scale.
enum Elo {
    static func strengths(for ids: [String], comparisons: [Comparison], k: Double = 32) -> [String: Double] {
        var rating = Dictionary(ids.map { ($0, 0.0) }, uniquingKeysWith: { a, _ in a })
        for c in comparisons {
            guard let ra = rating[c.placing], let rb = rating[c.opponent] else { continue }
            let score: Double
            switch c.outcome {
            case .placingWins: score = 1
            case .opponentWins: score = 0
            case .tie: score = 0.5
            case .skip: continue
            }
            let expected = 1 / (1 + pow(10, (rb - ra) / 400))
            rating[c.placing] = ra + k * (score - expected)
            rating[c.opponent] = rb - k * (score - expected)
        }
        return rating.mapValues { pow(10, $0 / 400) }
    }
}
