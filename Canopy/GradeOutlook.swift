import Foundation

// Port of web src/lib/gradeOutlook.ts — "what letter grade might I end up with?"
//
// Shared by the Final Grade Calculator and the per-assignment simulator. Given a
// monotone function gradeAt(score) (class grade as a function of the score on ONE
// remaining item), it finds the score ranges that earn an A / B / C / D / F and —
// only when there is enough real evidence — how likely each is.
//
// Probabilities come ONLY from the student's graded quizzes and tests. With too
// few of them there is no honest probability, so none is produced; the letter
// ranges are still shown. Letters are whole letters (A, B, C, D, F): +/- merged.

enum GradeOutlook {
    static let letters: [(letter: String, min: Double)] = [
        ("A", 90), ("B", 80), ("C", 70), ("D", 60), ("F", -.infinity),
    ]

    /// Fewest quiz/test scores we will base a probability on.
    static let minSamples = 4

    /// Whole letter (A/B/C/D/F) for a percent — the +/- variants are merged.
    static func baseLetter(_ percent: Double) -> String {
        for l in letters where percent >= l.min { return l.letter }
        return "F"
    }

    // MARK: Which scores count as evidence

    /// Quiz / test / exam style categories (the final exam itself excluded).
    static func isQuizOrTest(_ category: String?) -> Bool {
        guard let c = category, !c.isEmpty else { return false }
        if c.range(of: "final", options: .caseInsensitive) != nil { return false }
        return c.range(of: "quiz|test|exam|assessment", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Graded quiz & test percentages for a class, optionally leaving one assignment out.
    static func quizTestScores(_ homework: [Homework], excluding id: String? = nil) -> [Double] {
        homework.compactMap { h in
            guard h.id != id, isQuizOrTest(h.category) else { return nil }
            return gradedPercent(h)
        }
    }

    // MARK: Distribution maths

    // Lanczos log-gamma (g=7, n=9).
    static func lnGamma(_ zIn: Double) -> Double {
        let c: [Double] = [0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
                           -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7]
        if zIn < 0.5 { return log(Double.pi / sin(Double.pi * zIn)) - lnGamma(1 - zIn) }
        let z = zIn - 1
        var x = c[0]
        for i in 1..<9 { x += c[i] / (z + Double(i)) }
        let t = z + 7.5
        return 0.5 * log(2 * Double.pi) + (z + 0.5) * log(t) - t + log(x)
    }

    // Continued fraction for the regularised incomplete beta (Numerical Recipes betacf).
    private static func betacf(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let tiny = 1e-300
        var c = 1.0
        var d = 1 - ((a + b) * x) / (a + 1)
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var h = d
        for m in 1...200 {
            let mm = Double(m), m2 = 2 * mm
            var aa = (mm * (b - mm) * x) / ((a + m2 - 1) * (a + m2))
            d = 1 + aa * d; if abs(d) < tiny { d = tiny }
            c = 1 + aa / c; if abs(c) < tiny { c = tiny }
            d = 1 / d; h *= d * c
            aa = (-(a + mm) * (a + b + mm) * x) / ((a + m2) * (a + m2 + 1))
            d = 1 + aa * d; if abs(d) < tiny { d = tiny }
            c = 1 + aa / c; if abs(c) < tiny { c = tiny }
            d = 1 / d
            let del = d * c
            h *= del
            if abs(del - 1) < 1e-14 { break }
        }
        return h
    }

    private static func regIncBeta(_ x: Double, _ a: Double, _ b: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let bt = exp(lnGamma(a + b) - lnGamma(a) - lnGamma(b) + a * log(x) + b * log(1 - x))
        return x < (a + 1) / (a + b + 2) ? bt * betacf(a, b, x) / a : 1 - bt * betacf(b, a, 1 - x) / b
    }

    /// CDF of Student's t with `df` degrees of freedom.
    static func studentTCdf(_ t: Double, df: Double) -> Double {
        if t == .infinity { return 1 }
        if t == -.infinity { return 0 }
        let x = df / (df + t * t)
        let tail = 0.5 * regIncBeta(x, df / 2, 0.5)
        return t >= 0 ? 1 - tail : tail
    }

    static func studentTPdf(_ t: Double, df: Double) -> Double {
        exp(lnGamma((df + 1) / 2) - lnGamma(df / 2)) / sqrt(df * Double.pi) * pow(1 + (t * t) / df, -(df + 1) / 2)
    }

    /// Predictive model for the NEXT quiz/test score. A Student-t (not a plain bell
    /// curve) because a handful of scores says little about the true spread: the
    /// scale includes the uncertainty in the mean (× √(1 + 1/n)) and the tails are
    /// heavier with less data.
    struct ScoreModel {
        let n: Int
        let mean: Double
        /// Sample standard deviation of the past scores.
        let sd: Double
        /// Scale of the predictive distribution.
        let scale: Double
        let df: Double

        func cdf(_ x: Double) -> Double { GradeOutlook.studentTCdf((x - mean) / scale, df: df) }
        func pdf(_ x: Double) -> Double { GradeOutlook.studentTPdf((x - mean) / scale, df: df) / scale }
    }

    static func fitScoreModel(_ scores: [Double]) -> ScoreModel? {
        let valid = scores.filter { $0.isFinite }
        let n = valid.count
        guard n >= minSamples else { return nil }
        let mean = valid.reduce(0, +) / Double(n)
        let sd = sqrt(valid.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n - 1))
        // A floor of 2 points: scores are never perfectly repeatable, and a zero
        // spread would claim certainty the data can't support.
        let scale = max(2, sd) * sqrt(1 + 1 / Double(n))
        return ScoreModel(n: n, mean: mean, sd: sd, scale: scale, df: Double(n - 1))
    }

    // MARK: Bands

    struct Band: Identifiable {
        let letter: String
        /// Lowest score on the item that still earns this letter (0 = any score).
        let from: Double
        /// Score where the next letter up starts (100 for the top band).
        let to: Double
        /// Chance the score lands in this band (0–1); nil when there is no model.
        var probability: Double?
        var id: String { letter }
    }

    struct Result {
        /// Up to 3, lowest letter first (left → right on the bar).
        let bands: [Band]
        /// Present only when there were enough quiz/test scores for an honest probability.
        let model: ScoreModel?
        /// Chance of landing in a letter band not shown on the bar (0–1); 0 without a model.
        let otherProbability: Double
        let center: Double
    }

    /// Smallest score in [0,100] for which gradeAt(score) >= target; nil if even 100 can't do it.
    static func scoreNeeded(for target: Double, gradeAt: (Double) -> Double?) -> Double? {
        func at(_ s: Double) -> Double { gradeAt(s) ?? -.infinity }
        if at(0) >= target { return 0 }
        if at(100) < target { return nil }
        var lo = 0.0, hi = 100.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if at(mid) >= target { hi = mid } else { lo = mid }
        }
        return hi
    }

    static func build(gradeAt: (Double) -> Double?, model: ScoreModel?, fallbackCenter: Double) -> Result? {
        guard gradeAt(0) != nil, gradeAt(100) != nil else { return nil }
        let center = min(100, max(0, model?.mean ?? fallbackCenter))
        let starts: [Double?] = letters.map { $0.min == -.infinity ? 0 : scoreNeeded(for: $0.min, gradeAt: gradeAt) }
        // Reachable, non-empty bands (index 0 = A = highest).
        var all: [(letter: String, from: Double, to: Double)] = []
        var upper = 100.0
        for (i, l) in letters.enumerated() {
            guard let from = starts[i] else { continue }
            if from < upper { all.append((l.letter, from, upper)) }
            upper = min(upper, from)
        }
        guard !all.isEmpty else { return nil }

        // The band the typical score lands in, plus one neighbour either side.
        var c = all.firstIndex { center >= $0.from && center <= $0.to } ?? -1
        if c < 0 { c = center < all[all.count - 1].from ? all.count - 1 : 0 }
        let lo = max(0, min(c - 1, all.count - 3))
        let picked = Array(all[lo..<min(all.count, lo + 3)])

        // Scores above 100 (extra credit) count as the top band, below 0 as the bottom one.
        func edge(_ v: Double, atTop: Bool) -> Double {
            if v >= 100 && atTop { return .infinity }
            if v <= 0 && !atTop { return -.infinity }
            return v
        }
        let bands: [Band] = picked.map { b in
            var p: Double?
            if let m = model { p = max(0, m.cdf(edge(b.to, atTop: true)) - m.cdf(edge(b.from, atTop: false))) }
            return Band(letter: b.letter, from: b.from, to: b.to, probability: p)
        }.reversed() // lowest letter first
        let shown = bands.reduce(0) { $0 + ($1.probability ?? 0) }
        return Result(bands: bands, model: model, otherProbability: model == nil ? 0 : max(0, 1 - shown), center: center)
    }
}
