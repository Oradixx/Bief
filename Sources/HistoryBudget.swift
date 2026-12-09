// Budget et historique d'un fournisseur. Tout reste sur ce Mac : seules les valeurs numériques passées à
// UsageJournal.record et le montant saisi par la personne sont conservés. Aucun accès réseau.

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
        var monthly: Double { annual ? amount / 12 : amount }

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
    }

    struct WeekPeak: Equatable, Identifiable {
        let end: Date  // renouvellement de la semaine
        var peak: Double
        var covered: Bool
        let current: Bool
        var id: Date { end }
    }

    @Published private(set) var samples: [Sample] = []
    @Published private(set) var payments: [String: Payment] = [:]
    @Published private var titles: [String: String] = [:]  // libellés courants, jamais écrits sur le disque

    private let historyFile: URL
    private let paymentsFile: URL
    private var unsaved = false
    private var lastSave: Date?

    private static let saveInterval: TimeInterval = 600
    private nonisolated static let maximumSamples = 12_000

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
        for quota in reading.limits where quota.used.isFinite && quota.used >= 0 {
            let key = provider.rawValue + "/" + quota.id
            if titles[key] != quota.title { titles[key] = quota.title }
            let used = min(quota.used, 100)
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
        payments[provider.rawValue] = payment
        _ = Self.save(payments, to: paymentsFile)
    }

    func payment(for provider: Provider) -> Payment? { payments[provider.rawValue] }

    func title(of quota: String, for provider: Provider) -> String? { titles[provider.rawValue + "/" + quota] }

    // Séries d'un fournisseur, hebdomadaires d'abord, relevés dans l'ordre chronologique.
    func series(for provider: Provider) -> [(quota: String, samples: [Sample])] {
        Dictionary(grouping: samples.filter { $0.provider == provider.rawValue }, by: \.quota)
            .map { (quota: $0.key, samples: $0.value.sorted { $0.date < $1.date }) }
            .sorted {
                let first = $0.samples.last?.weekly == true, second = $1.samples.last?.weekly == true
                return first == second ? $0.quota < $1.quota : first
            }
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
        let recent = weekPeaks(series, now: now)
            .filter { !$0.current && now.timeIntervalSince($0.end) < 28 * 86400 }
            .prefix(Peak.weeks)
        let covered = recent.filter(\.covered).count
        return Peak(percent: covered >= Peak.required ? recent.map(\.peak).max() : nil, covered: covered)
    }

    // Relevés de la semaine qui se renouvelle à `reset`, dans l'ordre. Semaine précédente : `reset` moins 7 jours.
    nonisolated static func weekCurve(_ series: [Sample], reset: Date) -> [Sample] {
        series.filter { $0.weekly && sameWindow($0.reset, reset) }.sorted { $0.date < $1.date }
    }

    // L'heure de renouvellement annoncée peut varier de quelques secondes d'un relevé à l'autre.
    private nonisolated static func sameWindow(_ first: Date?, _ second: Date?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return abs(first.timeIntervalSince(second)) < 3600
    }

    private nonisolated static func hour(_ date: Date) -> Double { (date.timeIntervalSince1970 / 3600).rounded(.down) }

    // 35 jours pour les quotas hebdomadaires (4 semaines closes et la semaine en cours), 7 jours pour les autres.
    private nonisolated static func pruned(_ samples: [Sample], now: Date) -> [Sample] {
        let kept = samples.filter { now.timeIntervalSince($0.date) <= ($0.weekly ? 35 : 7) * 86400 }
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
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }
}

// Pas de @State : certaines installations de swiftc sans Xcode ne fournissent pas sa macro.
private final class BudgetDraft: ObservableObject {
    @Published var expanded = false
    @Published var editing = false
    @Published var amount = ""
    @Published var currency = "EUR"
    @Published var annual = false
}

struct HistoryBudget: View {
    let provider: Provider
    @ObservedObject var journal: UsageJournal
    @StateObject private var draft = BudgetDraft()

    init(provider: Provider, journal: UsageJournal) {
        self.provider = provider
        self.journal = journal
    }

    var body: some View {
        DisclosureGroup(isExpanded: $draft.expanded) {
            VStack(alignment: .leading, spacing: 8) {
                budget
                Divider()
                history(journal.series(for: provider))
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 6) {
                Text("Budget et historique")
                Spacer(minLength: 4)
                if let payment = journal.payment(for: provider) {
                    Text(price(payment.amount, payment.currency) + (payment.annual ? "/an" : "/mois"))
                        .monospacedDigit().lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { draft.expanded.toggle() }
        }
        .font(.caption)
    }

    @ViewBuilder private var budget: some View {
        if draft.editing {
            editor
        } else if let payment = journal.payment(for: provider) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Payé : " + price(payment.amount, payment.currency) + (payment.annual ? " par an" : " par mois"))
                    if payment.annual {
                        Text("Soit " + price(payment.monthly, payment.currency) + " par mois").foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button("Modifier") { edit(payment) }.controlSize(.small)
            }
        } else {
            HStack {
                Text("Aucun montant renseigné").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Ajouter") { edit(nil) }.controlSize(.small)
            }
        }
    }

    private var editor: some View {
        let amount = UsageJournal.Payment.amount(from: draft.amount)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Montant payé", text: $draft.amount)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Montant payé")
                Picker("Devise", selection: $draft.currency) {
                    ForEach(currencies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 80)
            }
            Picker("Période", selection: $draft.annual) {
                Text("Par mois").tag(false)
                Text("Par an").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            if !draft.amount.isEmpty && amount == nil {
                Text("Montant attendu : chiffres, deux décimales au plus.").foregroundStyle(.orange)
            }
            HStack {
                if journal.payment(for: provider) != nil {
                    Button("Effacer") {
                        journal.setPayment(nil, for: provider)
                        draft.editing = false
                    }
                }
                Spacer()
                Button("Annuler") { draft.editing = false }
                Button("Enregistrer") {
                    guard let amount else { return }
                    journal.setPayment(.init(amount: amount, currency: draft.currency, annual: draft.annual), for: provider)
                    draft.editing = false
                }
                .disabled(amount == nil)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder private func history(_ all: [(quota: String, samples: [UsageJournal.Sample])]) -> some View {
        // La purge n'a lieu qu'à un nouveau relevé : un fournisseur muet peut garder des points hors du graphique.
        let now = Date()
        let series = all.compactMap { item -> (quota: String, samples: [UsageJournal.Sample])? in
            let span: TimeInterval = (item.samples.last?.weekly == true ? 35 : 7) * 86400
            let recent = item.samples.filter { now.timeIntervalSince($0.date) < span }
            return recent.isEmpty ? nil : (item.quota, recent)
        }
        if series.isEmpty {
            Text("Aucun relevé récent").foregroundStyle(.secondary)
        } else {
            ForEach(series, id: \.quota) { item in
                let weekly = item.samples.last?.weekly == true
                let title = journal.title(of: item.quota, for: provider) ?? (weekly ? "Quota hebdomadaire" : "Quota")
                let weeks = weekly ? UsageJournal.weekPeaks(item.samples, now: now) : []
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(weekly ? "35 jours" : "7 jours").foregroundStyle(.secondary)
                    }
                    if weeks.isEmpty {
                        chart(item.samples, days: weekly ? 35 : 7, title: title)
                    } else {
                        WeekHistory(samples: item.samples, weeks: weeks, title: title)
                        peak(UsageJournal.weeklyPeak(item.samples, now: now))
                    }
                }
            }
            Text("Relevés conservés sur ce Mac · échelle 0–100 %")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func peak(_ peak: UsageJournal.Peak) -> some View {
        let value = peak.percent.map { "Pic hebdo observé \(Int($0.rounded())) %" } ?? "Pic hebdo non établi"
        return Text(value + " · \(peak.covered)/\(UsageJournal.Peak.weeks) semaines couvertes")
            .monospacedDigit().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .help("Semaines terminées. Couverte : un relevé dans les 12 h avant le renouvellement, ou 100 % atteint. "
                  + "Pic donné à partir de \(UsageJournal.Peak.required) semaines. Un pic bas ne garantit pas qu’une offre "
                  + "inférieure suffise.")
    }

    // Une ligne par fenêtre de quota : un renouvellement ne se lit pas comme une baisse progressive.
    private func chart(_ samples: [UsageJournal.Sample], days: Double, title: String) -> some View {
        let now = Date()
        return Chart(samples.indices, id: \.self) { index in
            let sample = samples[index]
            let window = sample.reset.map { String(Int(($0.timeIntervalSince1970 / 3600).rounded())) } ?? ""
            LineMark(x: .value("Date", sample.date), y: .value("Utilisé", sample.used),
                     series: .value("Fenêtre", window))
            if samples.count < 3 {
                PointMark(x: .value("Date", sample.date), y: .value("Utilisé", sample.used)).symbolSize(12)
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-days * 86400)...now)
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
        .accessibilityLabel("Historique, \(title)")
        .accessibilityValue(samples.last.map { "Dernier relevé \(Int($0.used.rounded())) %" } ?? "")
    }

    private var currencies: [String] {
        var codes = ["EUR", "USD", "GBP", "CHF", "CAD"]
        if !codes.contains(draft.currency) { codes.append(draft.currency) }
        return codes
    }

    // Le montant part toujours vide : seul un paiement déjà saisi est repris.
    private func edit(_ payment: UsageJournal.Payment?) {
        draft.amount = payment.map { $0.amount.formatted(.number.grouping(.never)) } ?? ""
        draft.currency = payment?.currency ?? Locale.current.currency?.identifier ?? "EUR"
        draft.annual = payment?.annual ?? false
        draft.editing = true
    }

    private func price(_ amount: Double, _ currency: String) -> String {
        amount.formatted(.currency(code: currency))
    }
}
