import Foundation

enum Outcome: String, Codable {
    case placingWins, opponentWins, tie, skip
}

struct Comparison: Codable, Hashable {
    let placing: String    // album being placed
    let opponent: String
    let outcome: Outcome
    let date: Date
}

/// Fits a strength per album from every comparison at once (order of picks doesn't matter).
/// Only decisive picks count; "too similar" and "too different" carry no evidence.
enum BradleyTerry {
    /// `prior`: games each album plays against a virtual average album, so albums that
    /// never lost don't run off to infinity. Kept tiny so it never overrides a real pick.
    /// `tiesAsHalfWins`: the old shortcut where "too similar" = half a win each, at full weight.
    static func strengths(for ids: [String], comparisons: [Comparison], tiesAsHalfWins: Bool = false,
                          prior: Double = 0.01, maxIterations: Int = 1000) -> [String: Double] {
        let n = ids.count
        guard n > 0 else { return [:] }
        let index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var wins = [Double](repeating: prior / 2, count: n)
        var games = [[Int: Double]](repeating: [:], count: n)
        for c in comparisons {
            guard let a = index[c.placing], let b = index[c.opponent], a != b else { continue }
            let score: Double
            switch c.outcome {
            case .placingWins: score = 1
            case .opponentWins: score = 0
            case .tie:
                guard tiesAsHalfWins else { continue }   // "too similar": no direct evidence
                score = 0.5
            case .skip: continue                         // "too different": no evidence
            }
            wins[a] += score
            wins[b] += 1 - score
            games[a][b, default: 0] += 1
            games[b][a, default: 0] += 1
        }

        // Minorization-maximization updates (Hunter 2004).
        var p = [Double](repeating: 1, count: n)
        for _ in 0..<maxIterations {
            var next = [Double](repeating: 0, count: n)
            for i in 0..<n {
                var denominator = prior / (p[i] + 1)
                for (j, count) in games[i] { denominator += count / (p[i] + p[j]) }
                next[i] = wins[i] / denominator
            }
            let scale = exp(next.reduce(0) { $0 + log($1) } / Double(n))
            var maxChange = 0.0
            for i in 0..<n {
                let value = next[i] / scale
                maxChange = max(maxChange, abs(value - p[i]) / p[i])
                p[i] = value
            }
            if maxChange < 1e-9 { break }
        }
        return Dictionary(zip(ids, p), uniquingKeysWith: { a, _ in a })
    }
}
