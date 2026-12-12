import Foundation

// Port of web src/lib/gradeEngine.ts — pure grade math. All percents 0–100.

// MARK: - GPA points (whole-letter scale; A- = 4.0, deliberately)

func unweightedGpaPoints(_ percent: Double) -> Double {
    if percent >= 90 { return 4.0 }
    if percent >= 80 { return 3.0 }
    if percent >= 70 { return 2.0 }
    if percent >= 60 { return 1.0 }
    return 0.0
}

/// Standard AP weighting: +1.0 on top of the unweighted points.
func weightedGpaPoints(_ percent: Double, isAp: Bool?) -> Double {
    unweightedGpaPoints(percent) + ((isAp ?? false) ? 1.0 : 0)
}

// MARK: - Category matching

/// Case/punctuation-insensitive normalisation ("Quizzes/Labs" → "quizzeslabs").
func normCat(_ s: String) -> String {
    s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "", options: .regularExpression)
}

/// "Quizzes - Short Writes" matches "Quiz"; "Tests" matches "Test": equal, or
/// one (≥3 chars) is a prefix of the other.
func categoriesMatch(_ a: String, _ b: String) -> Bool {
    let x = normCat(a), y = normCat(b)
    if x.isEmpty || y.isEmpty { return false }
    if x == y { return true }
    let (short, long) = x.count <= y.count ? (x, y) : (y, x)
    return short.count >= 3 && long.hasPrefix(short)
}

// MARK: - The grade model
//
// PowerSchool computes a class grade one of two ways:
//   • weighted classes — each category's percent is (points earned ÷ points
//     possible) across that category's graded items, then the category
//     percents are combined by the weight table (categories with nothing
//     graded yet drop out and the rest are re-normalised);
//   • points classes (no weight table) — total points earned ÷ total possible.
// Everything below mirrors that (and web src/lib/gradeEngine.ts), so a
// 100-point test moves a grade far more than a 5-point worksheet. When an
// item's points aren't known its points possible are estimated from the other
// items; if no item has points at all, items count equally.

/// Items flagged Exempt are left out of the grade entirely.
private func isExempt(_ h: Homework) -> Bool {
    h.flags?.range(of: "exempt", options: .caseInsensitive) != nil
}

/// The percent an assignment counts for, or nil while ungraded / exempt. A bare
/// number with no "/total" is NOT treated as a percent (it is a points value of unknown size).
func gradedPercent(_ h: Homework) -> Double? {
    if isExempt(h) { return nil }
    if let p = h.scorePercent, p.isFinite { return p }
    return GradesUtil.parseScorePercent(h.score)
}

/// Points possible parsed from score text like "18/20" or "--/30"; nil when not shown.
func pointsPossible(_ h: Homework) -> Double? {
    let s = h.score ?? ""
    guard let r = s.range(of: #"/\s*(\d+(?:\.\d+)?)"#, options: .regularExpression) else { return nil }
    let frag = s[r].dropFirst().trimmingCharacters(in: .whitespaces)
    guard let n = Double(frag), n > 0 else { return nil }
    return n
}

private func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    let mid = s.count / 2
    return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
}

/// Points-weighted percent over a set of graded items.
func pooledPercent(_ items: [Homework]) -> (percent: Double, estimated: Bool)? {
    let graded: [(percent: Double, possible: Double?)] = items.compactMap { h in
        guard let p = gradedPercent(h) else { return nil }
        return (p, pointsPossible(h))
    }
    if graded.isEmpty { return nil }
    let known = graded.compactMap(\.possible)
    if known.isEmpty {
        return (graded.reduce(0) { $0 + $1.percent } / Double(graded.count), false)
    }
    let fill = median(known)
    var earned = 0.0, possible = 0.0
    for g in graded {
        let p = g.possible ?? fill
        earned += (g.percent / 100) * p
        possible += p
    }
    return (earned / possible * 100, known.count < graded.count)
}

/// Percent for one weight category (points-weighted over its graded items).
func categoryAverage(assignments: [Homework], category: String) -> Double? {
    pooledPercent(assignments.filter { categoriesMatch($0.category ?? "", category) })?.percent
}

/// The ONE weight category an assignment belongs to: an exact (normalised) name
/// match wins, otherwise the closest prefix match — so nothing is counted twice.
private func bestCategory(_ category: String?, weightNames: [String]) -> String? {
    let x = normCat(category ?? "")
    if x.isEmpty { return nil }
    if let exact = weightNames.first(where: { normCat($0) == x }) { return exact }
    var best: String?
    var bestDiff = Int.max
    for n in weightNames where categoriesMatch(category ?? "", n) {
        let diff = abs(normCat(n).count - x.count)
        if diff < bestDiff { best = n; bestDiff = diff }
    }
    return best
}

private func weightedCalc(_ assignments: [Homework], _ weights: [String: Double]) -> (grade: Double, estimated: Bool)? {
    let names = weights.filter { $0.value > 0 }.map(\.key).sorted()
    var buckets: [String: [Homework]] = [:]
    for h in assignments {
        if let cat = bestCategory(h.category, weightNames: names) { buckets[cat, default: []].append(h) }
    }
    var active: [(avg: Double, weight: Double)] = []
    var estimated = false
    for (cat, items) in buckets {
        if let r = pooledPercent(items) {
            active.append((r.percent, weights[cat] ?? 0))
            if r.estimated { estimated = true }
        }
    }
    if active.isEmpty { return nil }
    let total = active.reduce(0) { $0 + $1.weight }
    guard total != 0 else { return nil }
    return (active.reduce(0) { $0 + ($1.weight / total) * $1.avg }, estimated)
}

// MARK: - Overall Grade

/// Weighted overall grade, renormalised over categories that have graded items.
func overallGrade(assignments: [Homework], weights: [String: Double]) -> Double? {
    weightedCalc(assignments, weights)?.grade
}

/// Whether an assignment's category is one the weight table knows about
/// (otherwise it can't move a weighted grade).
func categoryIsWeighted(_ category: String?, weights: [String: Double]) -> Bool {
    bestCategory(category, weightNames: weights.filter { $0.value > 0 }.map(\.key)) != nil
}

// MARK: - What-if Simulation

/// Inject a hypothetical assignment into `category` and return the projected grade.
func simulateWhatIf(assignments: [Homework], weights: [String: Double], category: String, percent: Double) -> Double? {
    let fake = Homework(id: "__whatif__", classId: "", title: "Hypothetical", description: "", dueDate: "",
                        completed: false, priority: "medium", source: "manual", sourceId: nil, score: nil,
                        scorePercent: percent, category: category, flags: nil)
    return overallGrade(assignments: assignments + [fake], weights: weights)
}

/// Swap one existing assignment's score for a hypothetical one.
func simulateScoreChange(assignments: [Homework], weights: [String: Double], assignmentId: String, percent: Double) -> Double? {
    let updated = assignments.map { h -> Homework in
        guard h.id == assignmentId else { return h }
        var m = h; m.scorePercent = percent; return m
    }
    return overallGrade(assignments: updated, weights: weights)
}

// MARK: - calcGrade (weighted, else points-based / mean)

enum GradeMethod: String { case weighted, average }

struct CalcGradeResult { var grade: Double?; var method: GradeMethod; var estimated = false }

func calcGrade(assignments: [Homework], weights: [String: Double]) -> CalcGradeResult {
    if let w = weightedCalc(assignments, weights) {
        return CalcGradeResult(grade: w.grade, method: .weighted, estimated: w.estimated)
    }
    guard let pooled = pooledPercent(assignments) else { return CalcGradeResult(grade: nil, method: .average) }
    return CalcGradeResult(grade: pooled.percent, method: .average, estimated: pooled.estimated)
}

// MARK: - Projection

struct GradePrediction {
    var oldGrade: Double?
    var newGrade: Double?
    var method: GradeMethod
    /// True when some items' points possible had to be estimated.
    var estimated = false
    /// Our recalculated current grade minus PowerSchool's. A big gap means the estimate is less trustworthy.
    var modelGap: Double?
}

/// Projects the class grade after `updated` replaces `assignments`, anchored on
/// PowerSchool's own grade (when known). Both states always go through the same
/// model — a weighted grade is never compared against a points grade.
func projectGrade(assignments: [Homework], updated: [Homework], weights: [String: Double], officialGrade: Double?) -> GradePrediction {
    let before = calcGrade(assignments: assignments, weights: weights)
    let after = calcGrade(assignments: updated, weights: weights)
    let estimated = before.estimated || after.estimated
    let comparable = before.method == after.method
    var gap: Double?
    if let official = officialGrade, let b = before.grade, comparable { gap = b - official }
    if let official = officialGrade, let b = before.grade, let a = after.grade, comparable {
        return GradePrediction(oldGrade: official, newGrade: max(0, official + (a - b)), method: after.method, estimated: estimated, modelGap: gap)
    }
    return GradePrediction(oldGrade: officialGrade ?? before.grade, newGrade: after.grade, method: after.method, estimated: estimated, modelGap: gap)
}

/// A copy of the assignment scored at `percent` (and no longer exempt, since a pretend score is meant to count).
private func withPercent(_ h: Homework, _ percent: Double) -> Homework {
    var m = h
    m.scorePercent = percent
    if let f = h.flags {
        let cleaned = f.replacingOccurrences(of: "exempt", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        m.flags = cleaned.isEmpty ? nil : cleaned
    }
    return m
}

/// Predict the class grade if ONE assignment scored `percent`.
func predictGradeChange(assignments: [Homework], weights: [String: Double], assignmentId: String,
                        percent: Double, officialGrade: Double?) -> GradePrediction {
    let updated = assignments.map { $0.id == assignmentId ? withPercent($0, percent) : $0 }
    return projectGrade(assignments: assignments, updated: updated, weights: weights, officialGrade: officialGrade)
}

/// Key a pretend score is stored under: stable across syncs when PowerSchool gave the item an id.
func overrideKey(_ h: Homework) -> String { h.sourceId ?? h.id }

/// The assignments with pretend scores applied (key = overrideKey).
func applyOverrides(_ assignments: [Homework], _ overrides: [String: Double]) -> [Homework] {
    assignments.map { h in overrides[overrideKey(h)].map { withPercent(h, $0) } ?? h }
}

// MARK: - Most Impactful Assignment

/// Which assignment most moved the grade between two snapshots (by sourceId/id).
func mostImpactfulAssignment(after: [Homework], before: [Homework], weights: [String: Double]) -> (homework: Homework, delta: Double)? {
    var beforeById: [String: Homework] = [:]
    for h in before { beforeById[h.sourceId ?? h.id] = h }
    let current = calcGrade(assignments: after, weights: weights)
    guard let currentGrade = current.grade else { return nil }

    var candidates: [(homework: Homework, delta: Double)] = []
    for hw in after {
        guard let old = beforeById[hw.sourceId ?? hw.id] else { continue }
        if hw.scorePercent == old.scorePercent { continue }
        if let a = hw.scorePercent, let b = old.scorePercent, abs(a - b) < 0.01 { continue }
        let reverted = after.map { h -> Homework in
            guard h.id == hw.id else { return h }
            var m = h; m.scorePercent = old.scorePercent; return m
        }
        let without = calcGrade(assignments: reverted, weights: weights)
        guard let wg = without.grade, without.method == current.method else { continue }
        let delta = currentGrade - wg
        if abs(delta) < 0.001 { continue }
        candidates.append((homework: hw, delta: delta))
    }
    return candidates.max { abs($0.delta) < abs($1.delta) }
}

// MARK: - Missing Work Impact

/// Rank Missing-flagged, unscored assignments by the grade hit of scoring 0. Largest first.
func missingWorkImpact(assignments: [Homework], weights: [String: Double]) -> [(homework: Homework, gradeImpactPercent: Double)] {
    let missing = assignments.filter {
        ($0.flags?.range(of: "missing", options: .caseInsensitive) != nil) && $0.scorePercent == nil
    }
    if missing.isEmpty { return [] }
    let baseGrade = calcGrade(assignments: assignments, weights: weights).grade ?? 100
    let results = missing.map { hw -> (homework: Homework, gradeImpactPercent: Double) in
        var withZero = hw; withZero.scorePercent = 0
        let projected = calcGrade(assignments: assignments.filter { $0.id != hw.id } + [withZero], weights: weights).grade ?? baseGrade
        return (homework: hw, gradeImpactPercent: max(0, baseGrade - projected))
    }
    return results.sorted { $0.gradeImpactPercent > $1.gradeImpactPercent }
}

// MARK: - AP detection (web src/lib/apDetection.ts)

enum APDetection {
    static func detectApFromName(_ name: String) -> Bool {
        name.range(of: #"\bAP\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            || name.range(of: #"\bAPUSH\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// MARK: - Exam stakes (web src/app/exams/page.tsx::examStakesText)

enum ExamStakes {
    private static let cutoffs: [(cutoff: Double, letter: String)] = [
        (97, "A+"), (93, "A"), (90, "A-"), (87, "B+"), (83, "B"), (80, "B-"),
        (77, "C+"), (73, "C"), (70, "C-"), (67, "D+"), (63, "D"), (60, "D-"), (0, "F"),
    ]

    /// Web copy: "Worth 20% of your grade — score below 75% and your B becomes a B-."
    /// nil when weight is out of range or the threshold is not in (0, 100].
    static func text(currentGrade g: Double, weight w: Double) -> String? {
        guard w > 0, w <= 100 else { return nil }
        guard let idx = cutoffs.firstIndex(where: { g >= $0.cutoff }) else { return nil }
        guard idx + 1 < cutoffs.count else { return nil }
        let drop = cutoffs[idx + 1]
        let frac = w / 100
        let threshold = (cutoffs[idx].cutoff - g * (1 - frac)) / frac
        guard threshold > 0, threshold <= 100 else { return nil }
        let wStr = w == w.rounded() ? String(Int(w)) : String(w)
        return "Worth \(wStr)% of your grade — score below \(String(format: "%.1f", threshold))% and your \(GradesUtil.letterFromPercent(g)) becomes a \(drop.letter)."
    }

    static func fallbackText(weight w: Double) -> String {
        let wStr = w == w.rounded() ? String(Int(w)) : String(w)
        return "Worth \(wStr)% of your grade."
    }
}
