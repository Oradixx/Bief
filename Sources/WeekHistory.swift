// Semaines d’un quota hebdomadaire, tirées du journal d’usage : courbe de la semaine en cours face à la précédente et à
// un usage régulier, puis le plus haut relevé de chaque semaine conservée.

import SwiftUI

struct WeekHistory: View {
    let samples: [UsageJournal.Sample]
    let weeks: [UsageJournal.WeekPeak]
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let comparison = UsageJournal.weekComparison(samples, weeks: weeks),
               UsageJournal.hasTrend(comparison.current) || UsageJournal.hasTrend(comparison.previous) {
                WeekChart(current: comparison.current, previous: comparison.previous, reset: comparison.reset,
                          shift: comparison.shift)
                    .accessibilityElement()
                    .accessibilityLabel(L10n.tr("Tendance de la semaine, \(title)", en: "Weekly trend, \(title)"))
                    .accessibilityValue(Self.trendSummary(current: comparison.current, previous: comparison.previous))
            }
            ForEach(weeks) { week in
                HStack(spacing: 8) {
                    Text(week.current ? L10n.tr("en cours", en: "current")
                         : L10n.tr("au ", en: "to ") + Values.dayAndMonth(week.end.addingTimeInterval(-1)))
                        .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 68, alignment: .leading)
                    QuotaBar(used: week.peak)
                    Text(L10n.percent(Int(week.peak.rounded()))).monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .help(L10n.tr("Plus haut relevé de chaque semaine. Une semaine sans relevé à sa fin peut avoir fini plus haut.",
                     en: "Highest reading of each week. A week with no reading at its end may have finished higher."))
    }

    private static func trendSummary(current: [UsageJournal.Sample], previous: [UsageJournal.Sample]) -> String {
        var parts: [String] = []
        if let last = current.last { parts.append(L10n.tr("cette semaine : ", en: "this week: ") + L10n.percent(Int(last.used.rounded()))) }
        if let prev = previous.last { parts.append(L10n.tr("semaine précédente : ", en: "previous week: ") + L10n.percent(Int(prev.used.rounded()))) }
        return parts.joined(separator: ", ")
    }
}

// La semaine précédente est décalée de l’écart entre les deux renouvellements (7 jours en général) : même jour à la même
// abscisse. Au-dessus du pointillé : trop rapide.
private struct WeekChart: View {
    let current: [UsageJournal.Sample]
    let previous: [UsageJournal.Sample]
    let reset: Date
    var shift: TimeInterval = 7 * 86400

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    Path {
                        $0.move(to: CGPoint(x: 0, y: size.height))
                        $0.addLine(to: CGPoint(x: size.width, y: 0))
                    }
                    .stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    line(previous, shift: shift, in: size)
                        .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    line(current, shift: 0, in: size)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            }
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.06)))
            HStack(spacing: 8) {
                if UsageJournal.hasTrend(current) { legend(L10n.tr("cette semaine", en: "this week"), Color.accentColor, width: 2) }
                if UsageJournal.hasTrend(previous) { legend(L10n.tr("précédente", en: "previous"), Color.secondary.opacity(0.45), width: 1.5) }
                legend(L10n.tr("usage régulier", en: "steady usage"), Color.secondary.opacity(0.6), width: 1, dash: [3, 2])
            }
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    // La courbe part de 0 % au début de la semaine.
    private func line(_ samples: [UsageJournal.Sample], shift: TimeInterval, in size: CGSize) -> Path {
        let start = reset.addingTimeInterval(-7 * 86400)
        return Path { path in
            guard UsageJournal.hasTrend(samples) else { return }
            path.move(to: CGPoint(x: 0, y: size.height))
            for sample in samples {
                let elapsed = sample.date.addingTimeInterval(shift).timeIntervalSince(start)
                path.addLine(to: CGPoint(x: size.width * min(1, max(0, elapsed / (7 * 86400))),
                                         y: size.height * (1 - min(100, max(0, sample.used)) / 100)))
            }
        }
    }

    private func legend(_ name: String, _ color: Color, width: CGFloat, dash: [CGFloat] = []) -> some View {
        HStack(spacing: 3) {
            Path {
                $0.move(to: CGPoint(x: 0, y: 1))
                $0.addLine(to: CGPoint(x: 8, y: 1))
            }
            .stroke(color, style: StrokeStyle(lineWidth: width, dash: dash))
            .frame(width: 8, height: 2)
            Text(name).fixedSize()
        }
    }
}
