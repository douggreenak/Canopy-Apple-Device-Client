import SwiftUI

// Port of web src/components/GradeOutlookChart.tsx.
// A traffic-light bar of letter grades (A, B, C, D, F — no +/-). When there are
// enough quiz/test scores, a bell curve of likely scores sits on top of it with
// the chance of each letter; otherwise only the bar is shown.

struct GradeOutlookChart: View {
    let outlook: GradeOutlook.Result
    /// What the x-axis score is, e.g. "final exam" — used in the caption.
    let what: String
    /// Optional second marker (e.g. the simulator slider).
    var marker: Double? = nil
    /// How many graded quiz/test scores exist (for the "not enough data" note).
    var sampleCount: Int = 0
    /// Replaces the default "not enough data" note when no probability can be shown.
    var noProbabilityReason: String? = nil

    private let curveHeight: CGFloat = 90
    private let barHeight: CGFloat = 26

    private func color(_ letter: String) -> Color {
        switch letter {
        case "A", "B": return .green
        case "C": return .orange
        default: return .red
        }
    }

    private func pct(_ p: Double) -> String {
        p > 0 && p < 0.005 ? "<1" : String(Int((p * 100).rounded()))
    }

    private var accessibilitySummary: String {
        var s = "Letter grade ranges by \(what) score: " + outlook.bands.map { "\($0.letter) from \(String(format: "%.1f", $0.from))" }.joined(separator: ", ")
        if outlook.model != nil {
            s += ". Chance of each: " + outlook.bands.map { "\($0.letter) \(pct($0.probability ?? 0)) percent" }.joined(separator: ", ")
        }
        return s
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                let x: (Double) -> CGFloat = { CGFloat(min(100, max(0, $0)) / 100) * w }
                let barY: CGFloat = outlook.model != nil ? curveHeight + 4 : 0
                ZStack(alignment: .topLeading) {
                    if let m = outlook.model {
                        curve(model: m, width: w, x: x)
                    }
                    // traffic-light bar
                    ForEach(outlook.bands) { b in
                        let bw = x(b.to) - x(b.from)
                        ZStack {
                            Rectangle().fill(color(b.letter).opacity(0.75))
                            if bw > 14 {
                                Text(b.letter).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                            }
                        }
                        .frame(width: max(0, bw - 1), height: barHeight)
                        .offset(x: x(b.from), y: barY)
                    }
                    // boundary labels
                    ForEach(outlook.bands.dropFirst()) { b in
                        Text(String(format: "%.1f", b.from))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .fixedSize()
                            .position(x: x(b.from), y: barY + barHeight + 9)
                    }
                    if let m = outlook.model {
                        Rectangle().fill(Color.accentColor).frame(width: 2, height: barY + barHeight + 4)
                            .offset(x: x(m.mean) - 1, y: 4)
                        Text("\(Int(m.mean.rounded()))")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.accentColor)
                            .fixedSize()
                            .position(x: x(m.mean), y: barY + barHeight + 18)
                    }
                    if let mk = marker {
                        Rectangle().fill(Color.primary).frame(width: 2, height: barHeight + 10)
                            .offset(x: x(mk) - 1, y: barY - 6)
                    }
                }
            }
            .frame(height: (outlook.model != nil ? curveHeight + 4 : 0) + barHeight + 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)

            if let m = outlook.model {
                HStack(spacing: 14) {
                    ForEach(Array(outlook.bands.reversed())) { b in
                        Text("\(Text(b.letter).foregroundColor(color(b.letter))) \(pct(b.probability ?? 0))%")
                            .font(.caption.weight(.semibold))
                    }
                    if outlook.otherProbability >= 0.005 {
                        Text("other grades \(pct(outlook.otherProbability))%").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Probability is calculated from the data of your \(m.n) graded quizzes and tests (average \(Int(m.mean.rounded()))%, typical swing ±\(Int(m.sd.rounded())) points). The bell curve shows how likely each \(what) score is; the bar shows the letter grade you'd finish the class with.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                Text((noProbabilityReason
                      ?? "No probability shown: it is calculated from your graded quizzes and tests, and you have \(sampleCount) (at least \(GradeOutlook.minSamples) are needed for a trustworthy estimate).")
                     + " The bar shows the letter grade you'd finish the class with for each \(what) score.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private func curve(model: GradeOutlook.ScoreModel, width w: CGFloat, x: @escaping (Double) -> CGFloat) -> some View {
        let peak = (0...100).map { model.pdf(Double($0)) }.max() ?? 1
        let pts: [CGPoint] = (0...100).map { s in
            CGPoint(x: x(Double(s)), y: curveHeight - CGFloat(model.pdf(Double(s)) / peak) * (curveHeight - 8))
        }
        let line = Path { p in
            p.move(to: pts[0]); for pt in pts.dropFirst() { p.addLine(to: pt) }
        }
        let area = Path { p in
            p.move(to: pts[0]); for pt in pts.dropFirst() { p.addLine(to: pt) }
            p.addLine(to: CGPoint(x: w, y: curveHeight)); p.addLine(to: CGPoint(x: 0, y: curveHeight)); p.closeSubpath()
        }
        ZStack(alignment: .topLeading) {
            ForEach(outlook.bands) { b in
                Rectangle().fill(color(b.letter).opacity(0.28))
                    .frame(width: max(0, x(b.to) - x(b.from)), height: curveHeight)
                    .offset(x: x(b.from))
            }
            .mask(area)
            line.stroke(Color.accentColor, lineWidth: 2)
            Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: w, height: 1).offset(y: curveHeight)
        }
    }
}
