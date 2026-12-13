// Budget et historique d'un fournisseur. Tout reste sur ce Mac : seules les valeurs numériques passées à
// UsageJournal.record et ce que la personne saisit de son paiement sont conservés. Rien ici n'accède au réseau.

import AppKit
import Charts
import SwiftUI

@MainActor
final class UsageJournal: ObservableObject {
    struct Sample: Codable, Equatable {
        let provider: String
        let quota: String
        var date: Date
        var used: Double  // 0 à 100
        let reset: Date?
        let weekly: Bool
    }

    struct Payment: Codable, Equatable {
        let amount: Double
        let currency: String  // code ISO 4217
        let annual: Bool
        // Facultatifs : un fichier écrit sans eux se relit tel quel.
        var plan: String? = nil
        var due: Date? = nil  // prochaine échéance
        var offerEnd: Date? = nil  // dernier jour d'un prix temporaire
        var detected: String? = nil  // forfait annoncé par le client à la saisie
        var publicPrice: Double? = nil  // prix du catalogue à la saisie, pour signaler un changement
        var publicCurrency: String? = nil
        var monthly: Double { annual ? amount / 12 : amount }

        func isOfferOver(now: Date = Date(), calendar: Calendar = .current) -> Bool {
            offerEnd.map { calendar.startOfDay(for: $0) < calendar.startOfDay(for: now) } ?? false
        }

        // Virgule ou point décimal ; zéro est un montant valide (offre gratuite).
        nonisolated static func amount(from text: String) -> Double? {
            let number = text.filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
            guard number.range(of: #"^[0-9]{1,7}([.][0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
            return Double(number)
        }
    }

    // percent est nil tant que moins de `required` semaines sont couvertes.
    struct Peak: Equatable {
        let percent: Double?
        let covered: Int
        nonisolated static let weeks = 4
        nonisolated static let required = 3
        var text: String {
            (percent.map { L10n.tr("Pic hebdo observé \(L10n.percent(Int($0.rounded())))", en: "Weekly peak observed \(L10n.percent(Int($0.rounded())))") }
                ?? L10n.tr("Pic hebdo non établi", en: "Weekly peak not established"))
                + L10n.tr(" · \(covered)/\(Self.weeks) semaines couvertes", en: " · \(covered)/\(Self.weeks) weeks covered")
        }
        static var help: String {
            L10n.tr("Semaines terminées. Couverte : un relevé dans les 12 h avant le renouvellement, ou 100 % atteint. "
                    + "Pic donné à partir de \(required) semaines. Un pic bas ne garantit pas qu’une offre inférieure suffise.",
                    en: "Completed weeks. Covered: a reading within 12 h before the reset, or 100% reached. "
                    + "Peak given from \(required) weeks. A low peak does not guarantee that a lower plan would be enough.")
        }
    }

    struct WeekPeak: Equatable, Identifiable {
        let end: Date  // renouvellement de la semaine
        var peak: Double
        var covered: Bool
        let current: Bool
        var id: Date { end }
    }

    private struct CachedWeeks {
        let firstSample: Date?
        let peaks: [WeekPeak]
    }

    private var weeksByProvider: [String: [String: CachedWeeks]] = [:]
    private var seriesByProvider: [String: [(quota: String, samples: [Sample])]] = [:]

    @Published private(set) var samples: [Sample] = [] {
        didSet {
            weeksByProvider.removeAll()
            seriesByProvider.removeAll()
        }
    }
    @Published private(set) var payments: [String: Payment] = [:]
    @Published private var titles: [String: String] = [:]  // libellés courants, jamais écrits sur le disque

    private let historyFile: URL
    private let paymentsFile: URL
    private var unsaved = false
    private var lastSave: Date?

    private static let saveInterval: TimeInterval = 600
    /// Conservation des quotas hebdomadaires, en jours (8 semaines) ; les autres quotas restent 7 jours.
    nonisolated static let weeklyDays = 56.0
    // Un point par heure : 1 344 par série hebdomadaire. La limite en laisse tenir plus d'une quinzaine, avec les autres.
    private nonisolated static let maximumSamples = 24_000

    convenience init() {
        self.init(directory: AppIdentity.dataDirectory)
    }

    init(directory: URL) {
        historyFile = directory.appendingPathComponent("usage-history.json")
        paymentsFile = directory.appendingPathComponent("payments.json")
        samples = Self.load([Sample].self, from: historyFile) ?? []
        payments = Self.load([String: Payment].self, from: paymentsFile) ?? [:]
        // Le journal vit autant que l'app : l'observateur n'a pas à être retiré.
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    // Un point par heure et par fenêtre de quota, au plus haut relevé de l'heure.
    func record(_ reading: Reading, for provider: Provider, at date: Date) {
        var updated = samples
        var changed = false
        // Les compteurs sans pourcentage n'entrent pas dans le journal.
        for quota in reading.limits {
            guard let raw = quota.used, raw.isFinite, raw >= 0 else { continue }
            let key = provider.rawValue + "/" + quota.id
            if titles[key] != quota.title { titles[key] = quota.title }
            let used = min(raw, 100)
            let hour = Self.hour(date)
            if let index = updated.lastIndex(where: {
                $0.provider == provider.rawValue && $0.quota == quota.id && Self.hour($0.date) == hour
                    && $0.weekly == quota.weekly && Self.sameWindow($0.reset, quota.reset)
            }) {
                guard used > updated[index].used else { continue }
                updated[index].used = used
                updated[index].date = date
            } else {
                updated.append(Sample(provider: provider.rawValue, quota: quota.id, date: date, used: used,
                                      reset: quota.reset, weekly: quota.weekly))
            }
            changed = true
        }
        let kept = Self.pruned(updated, now: date)
        if changed || kept.count != samples.count {
            samples = kept
            unsaved = true
        }
        if unsaved, lastSave.map({ abs(date.timeIntervalSince($0)) >= Self.saveInterval }) ?? true {
            flush()
            lastSave = date
        }
    }

    func flush() {
        if unsaved, Self.save(samples, to: historyFile) { unsaved = false }
    }

    func setPayment(_ payment: Payment?, for provider: Provider) {
        setPayment(payment, forKey: provider.rawValue)
    }

    // La clé d'un abonnement qui n'est pas un fournisseur commence par « custom/ ».
    func setPayment(_ payment: Payment?, forKey key: String) {
        payments[key] = payment
        _ = Self.save(payments, to: paymentsFile)
    }

    func payment(for provider: Provider) -> Payment? { payments[provider.rawValue] }

    func title(of quota: String, for provider: Provider) -> String? { titles[provider.rawValue + "/" + quota] }

    private func series(forKey key: String) -> [(quota: String, samples: [Sample])] {
        if let cached = seriesByProvider[key] { return cached }
        let built = Self.orderedSeries(samples.filter { $0.provider == key })
        seriesByProvider[key] = built
        return built
    }

    // Séries d'un fournisseur, hebdomadaires d'abord, relevés dans l'ordre chronologique.
    func series(for provider: Provider) -> [(quota: String, samples: [Sample])] {
        series(forKey: provider.rawValue)
    }

    /// Le pic associé à chaque abonnement parmi les fournisseurs demandés, à la même date.
    func subscriptionPeaks(for keys: Set<String>, now: Date) -> [String: Peak] {
        guard !keys.isEmpty else { return [:] }
        var peaks: [String: Peak] = [:]
        for provider in keys {
            guard let series = series(forKey: provider).first, series.samples.last?.weekly == true else { continue }
            let recent = series.samples.filter { now.timeIntervalSince($0.date) < Self.weeklyDays * 86400 }
            let weeks = weeks(for: provider, quota: series.quota, recent: recent, now: now)
            peaks[provider] = Self.weeklyPeak(from: weeks, now: now)
        }
        return peaks
    }

    private static func orderedSeries(_ samples: [Sample]) -> [(quota: String, samples: [Sample])] {
        Dictionary(grouping: samples, by: \.quota)
            .map { (quota: $0.key, samples: $0.value.sorted { $0.date < $1.date }) }
            .sorted {
                let first = $0.samples.last?.weekly == true, second = $1.samples.last?.weekly == true
                return first == second ? $0.quota < $1.quota : first
            }
    }

    nonisolated static func recentSamples(_ samples: [Sample], now: Date) -> [Sample] {
        let days = samples.last?.weekly == true ? weeklyDays : 7
        let cutoff = now.addingTimeInterval(-days * 86400)
        return samples.filter { $0.date > cutoff && $0.date <= now }
    }

    nonisolated static func hasTrend(_ samples: [Sample]) -> Bool {
        guard let first = samples.first else { return false }
        return samples.dropFirst().contains { $0.date != first.date }
    }

    /// Le budget et l’historique utilisent la même série récente, triée puis filtrée par date.
    func weeks(for provider: String, quota: String, recent: [Sample], now: Date) -> [WeekPeak] {
        let first = recent.first?.date
        // Depuis la dernière modification du journal, le premier relevé identifie le suffixe conservé.
        if let cached = weeksByProvider[provider]?[quota], cached.firstSample == first,
           cached.peaks.allSatisfy({ $0.current == ($0.end > now) }) {
            return cached.peaks
        }
        let weeks = Self.weekPeaks(recent, now: now)
        weeksByProvider[provider, default: [:]][quota] = CachedWeeks(firstSample: first, peaks: weeks)
        return weeks
    }

    // Plus haut relevé de chaque semaine d'une même série, la plus récente d'abord. Une semaine est couverte par un
    // relevé dans les 12 h avant son renouvellement, ou une fois 100 % atteint puisqu'elle ne peut plus monter.
    nonisolated static func weekPeaks(_ series: [Sample], now: Date) -> [WeekPeak] {
        let dated = series.compactMap { sample -> (reset: Date, sample: Sample)? in
            guard sample.weekly, let reset = sample.reset, sample.date <= reset,
                  reset.timeIntervalSince(sample.date) <= 7 * 86400 + 120 else { return nil }
            return (reset, sample)
        }.sorted { $0.reset > $1.reset }

        var weeks: [WeekPeak] = []
        for (reset, sample) in dated {
            let covers = reset.timeIntervalSince(sample.date) <= 12 * 3600 || sample.used >= 100
            if let last = weeks.indices.last, sameWindow(weeks[last].end, reset) {
                weeks[last].peak = max(weeks[last].peak, sample.used)
                weeks[last].covered = weeks[last].covered || covers
            } else {
                weeks.append(WeekPeak(end: reset, peak: sample.used, covered: covers, current: reset > now))
            }
        }
        return weeks
    }

    // Plus haut relevé des 4 dernières semaines closes.
    nonisolated static func weeklyPeak(_ series: [Sample], now: Date) -> Peak {
        weeklyPeak(from: weekPeaks(series, now: now), now: now)
    }

    nonisolated static func weeklyPeak(from weeks: [WeekPeak], now: Date) -> Peak {
        let recent = weeks.filter { !$0.current && now.timeIntervalSince($0.end) < 28 * 86400 }
            .prefix(Peak.weeks)
        let covered = recent.filter(\.covered).count
        return Peak(percent: covered >= Peak.required ? recent.map(\.peak).max() : nil, covered: covered)
    }

    // Relevés de la semaine qui se renouvelle à `reset`, dans l'ordre. Semaine précédente : `reset` moins 7 jours.
    nonisolated static func weekCurve(_ series: [Sample], reset: Date) -> [Sample] {
        series.filter { $0.weekly && sameWindow($0.reset, reset) }.sorted { $0.date < $1.date }
    }

    /// Courbes de la semaine en cours et de la précédente. La précédente est l’entrée qui suit dans `weeks` (la plus
    /// récente d’abord), décalée de l’écart réel entre les deux renouvellements : un renouvellement décalé d’une heure
    /// ou d’un jour ne la fait pas disparaître. Une entrée trop éloignée (semaine sans relevé) n’est pas « la précédente ».
    struct WeekComparison {
        let reset: Date
        let current: [Sample]
        let previous: [Sample]
        let shift: TimeInterval  // à ajouter aux dates de `previous` pour les placer dans la semaine en cours
    }

    nonisolated static func weekComparison(_ series: [Sample], weeks: [WeekPeak]) -> WeekComparison? {
        guard let index = weeks.firstIndex(where: \.current) else { return nil }
        let reset = weeks[index].end
        var previous: [Sample] = []
        var shift: TimeInterval = 7 * 86400
        // Un renouvellement décalé en cours de semaine donne deux entrées « en cours » : la précédente est la première
        // entrée close dont l’écart est d’une semaine à peu près.
        for week in weeks[(index + 1)...] where !week.current {
            let gap = reset.timeIntervalSince(week.end)
            guard gap >= 3.5 * 86400, gap <= 10.5 * 86400 else { continue }
            previous = weekCurve(series, reset: week.end)
            shift = gap
            break
        }
        return WeekComparison(reset: reset, current: weekCurve(series, reset: reset), previous: previous, shift: shift)
    }

    // L'heure de renouvellement annoncée peut varier de quelques secondes d'un relevé à l'autre.
    private nonisolated static func sameWindow(_ first: Date?, _ second: Date?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return abs(first.timeIntervalSince(second)) < 3600
    }

    private nonisolated static func hour(_ date: Date) -> Double { (date.timeIntervalSince1970 / 3600).rounded(.down) }

    private nonisolated static func pruned(_ samples: [Sample], now: Date) -> [Sample] {
        let kept = samples.filter { now.timeIntervalSince($0.date) <= ($0.weekly ? weeklyDays : 7) * 86400 }
        guard kept.count > maximumSamples else { return kept }
        return Array(kept.sorted { $0.date < $1.date }.suffix(maximumSamples))
    }

    // Un fichier illisible est mis de côté, pour que l'écriture suivante ne le détruise pas.
    private nonisolated static func load<Value: Decodable>(_ type: Value.Type, from file: URL) -> Value? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(type, from: data) { return value }
        let aside = file.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    private nonisolated static func save<Value: Encodable>(_ value: Value, to file: URL) -> Bool {
        do {
            try AppIdentity.write(value, to: file)
            return true
        } catch {
            return false
        }
    }
}

// Pas de @State : certaines installations de swiftc sans Xcode ne fournissent pas sa macro.
private final class Disclosure: ObservableObject {
    @Published var expanded = false
}

struct HistoryDisclosure: View {
    let provider: Provider
    let open: (SettingsPane) -> Void
    @ObservedObject var budget: BudgetModel
    private var journal: UsageJournal { budget.journal }
    @StateObject private var disclosure = Disclosure()

    init(provider: Provider, budget: BudgetModel, open: @escaping (SettingsPane) -> Void) {
        self.provider = provider
        self.open = open
        self.budget = budget
    }

    var body: some View {
        DisclosureGroup(isExpanded: $disclosure.expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(journal.payment(for: provider) == nil ? L10n.tr("Aucun montant renseigné", en: "No amount entered")
                         : budget.planName(provider.rawValue) ?? L10n.tr("Paiement confirmé", en: "Payment confirmed"))
                        .foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(journal.payment(for: provider) == nil ? L10n.tr("Ajouter…", en: "Add…") : L10n.tr("Modifier…", en: "Edit…")) {
                        budget.startEditing(provider.rawValue)
                        open(.subscription(provider.rawValue))
                    }
                    .controlSize(.small)
                }
                Divider()
                QuotaHistory(provider: provider, journal: journal, showBudgetPeak: true)
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 6) {
                Text(L10n.tr("Budget et historique", en: "Budget and history"))
                Spacer(minLength: 4)
                if let payment = journal.payment(for: provider) {
                    Text(Budget.price(payment.amount, payment.currency) + (payment.annual ? L10n.tr("/an", en: "/yr") : L10n.tr("/mois", en: "/mo")))
                        .monospacedDigit().lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { disclosure.expanded.toggle() }
        }
        .font(.caption)
    }

}

struct TrendDisclosure: View {
    let provider: Provider
    @ObservedObject var journal: UsageJournal
    var quota: Quota? = nil
    var compact = false
    @StateObject private var disclosure = Disclosure()

    /// Sous la première limite hebdomadaire chiffrée, ou en fin de carte si le client n’en fournit pas.
    static func anchor(in quotas: [Quota]) -> Quota? { quotas.first { $0.weekly && $0.used != nil } }

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 6) {
                    Button { disclosure.expanded.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(L10n.tr("Tendance et historique", en: "Trend and history"))
                            Image(systemName: disclosure.expanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold)).imageScale(.small).accessibilityHidden(true)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(disclosure.expanded ? L10n.tr("Déplié", en: "Expanded") : L10n.tr("Replié", en: "Collapsed"))
                    history
                }
            } else {
                DisclosureGroup(isExpanded: $disclosure.expanded) {
                    history.padding(.top, 4)
                } label: {
                    Text(L10n.tr("Tendance et historique", en: "Trend and history"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { disclosure.expanded.toggle() }
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var history: some View {
        if disclosure.expanded { QuotaHistory(provider: provider, journal: journal, quota: quota) }
    }
}

struct QuotaHistory: View {
    let provider: Provider
    @ObservedObject var journal: UsageJournal
    var quota: Quota? = nil
    var showBudgetPeak = false

    var body: some View {
        // La purge n'a lieu qu'à un nouveau relevé : un fournisseur muet peut garder des points hors du graphique.
        let now = Date()
        let series = journal.series(for: provider).compactMap { item -> (quota: String, samples: [UsageJournal.Sample])? in
            if let quota, item.quota != quota.id { return nil }
            let recent = UsageJournal.recentSamples(item.samples, now: now)
            return recent.isEmpty ? nil : (item.quota, recent)
        }
        if series.isEmpty {
            Text(L10n.tr("Aucun relevé récent", en: "No recent readings")).foregroundStyle(.secondary)
        } else {
            ForEach(series, id: \.quota) { item in
                let weekly = item.samples.last?.weekly == true
                let title = quota?.title ?? journal.title(of: item.quota, for: provider)
                    ?? (weekly ? L10n.tr("Quota hebdomadaire", en: "Weekly quota") : "Quota")
                let weeks = weekly ? journal.weeks(for: provider.rawValue, quota: item.quota, recent: item.samples, now: now) : []
                let trend = UsageJournal.hasTrend(item.samples)
                VStack(alignment: .leading, spacing: 3) {
                    if quota == nil || (!trend && weeks.isEmpty) {
                        HStack {
                            Text(title).lineLimit(1)
                            Spacer(minLength: 4)
                            if !weeks.isEmpty {
                                Text(L10n.tr("Pics par semaine", en: "Peaks per week")).foregroundStyle(.secondary)
                            } else if trend {
                                Text(weekly ? L10n.tr("Sur 8 semaines", en: "Over 8 weeks") : L10n.tr("Sur 7 jours", en: "Over 7 days")).foregroundStyle(.secondary)
                            } else if let last = item.samples.last {
                                Text(L10n.tr("Dernier relevé · ", en: "Last reading · ") + L10n.percent(Int(last.used.rounded()))).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !weeks.isEmpty {
                        WeekHistory(samples: item.samples, weeks: weeks, title: title)
                        if showBudgetPeak { peak(UsageJournal.weeklyPeak(from: weeks, now: now)) }
                    } else if trend {
                        chart(item.samples, days: weekly ? UsageJournal.weeklyDays : 7, title: title, now: now)
                    }
                }
            }
            Text(L10n.tr("Relevés conservés sur ce Mac", en: "Readings kept on this Mac"))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func peak(_ peak: UsageJournal.Peak) -> some View {
        Text(peak.text).monospacedDigit().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .help(UsageJournal.Peak.help)
    }

    // Une ligne par fenêtre de quota : un renouvellement ne se lit pas comme une baisse progressive.
    private func chart(_ samples: [UsageJournal.Sample], days: Double, title: String, now: Date) -> some View {
        let windows = samples.map { sample in
            sample.reset.map { String(Int(($0.timeIntervalSince1970 / 3600).rounded())) } ?? ""
        }
        let counts = Dictionary(grouping: windows, by: { $0 }).mapValues(\.count)
        return Chart(samples.indices, id: \.self) { index in
            let sample = samples[index]
            let window = windows[index]
            LineMark(x: .value(L10n.tr("Date", en: "Date"), sample.date), y: .value(L10n.tr("Utilisé", en: "Used"), sample.used),
                     series: .value(L10n.tr("Fenêtre", en: "Window"), window))
            if counts[window] == 1 || samples.count < 3 {
                PointMark(x: .value(L10n.tr("Date", en: "Date"), sample.date), y: .value(L10n.tr("Utilisé", en: "Used"), sample.used)).symbolSize(12)
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-days * 86400)...now)
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
        .accessibilityLabel(L10n.tr("Historique, \(title)", en: "History, \(title)"))
        .accessibilityValue(samples.last.map { L10n.tr("Dernier relevé \(L10n.percent(Int($0.used.rounded())))", en: "Last reading \(L10n.percent(Int($0.used.rounded())))") } ?? "")
    }
}
