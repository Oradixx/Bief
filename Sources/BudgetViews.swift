// Interface du budget : carte « Mon budget », détail d’un abonnement et saisie du paiement.
// Pas de @State : certaines installations de swiftc sans Xcode ne fournissent pas sa macro.

import SwiftUI

/// Données d’arbitrage de la carte ; `nil` : indices désactivés.
struct ArbitrageInput {
    var monthly: ModelShares?
}

struct BudgetCard: View {
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var budget: BudgetModel
    let open: (SettingsPane) -> Void
    var compact = false
    var arbitrage: ArbitrageInput?

    var body: some View {
        let payments = budget.journal.payments
        Card(compact: compact) {
            Button { budget.cardExpanded.toggle() } label: {
                HStack {
                    Label { Text(L10n.tr("Mon budget", en: "My budget")) } icon: { Image(systemName: "wallet.pass").panelLogoStyle() }
                        .font(compact ? .body.weight(.semibold) : .headline)
                    Spacer(minLength: 4)
                    Text(budget.total).font(.caption).monospacedDigit()
                    Image(systemName: budget.cardExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(budget.cardExpanded ? L10n.tr("Déplié", en: "Expanded") : L10n.tr("Replié", en: "Collapsed"))
            if payments.values.contains(where: { $0.isOfferOver() }) {
                Text(L10n.tr("Offre terminée · budget à revoir", en: "Offer ended · check budget")).font(.caption).foregroundStyle(.orange)
            }
            if budget.cardExpanded {
                Divider()
                if payments.isEmpty {
                    Text(L10n.tr("Aucun paiement confirmé", en: "No confirmed payment")).font(.caption).foregroundStyle(.secondary)
                }
                let keys = budget.keys.filter { payments[$0] != nil }
                let paidProviders = Set(keys.filter { key in
                    (payments[key]?.amount ?? 0) > 0 && Provider(rawValue: key) != nil
                })
                let peaks = budget.journal.subscriptionPeaks(for: paidProviders, now: Date())
                VStack(alignment: .leading, spacing: compact ? 5 : 8) {
                    ForEach(keys, id: \.self) { line($0, payments[$0]!, peak: peaks[$0], hints: hints(for: $0, payments[$0]!)) }
                }
                Divider()
                Button { open(.overview) } label: {
                    HStack {
                        Label(L10n.tr("Réglages des abonnements", en: "Subscription settings"), systemImage: "gearshape")
                        Spacer()
                        Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                    }
                    .font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Indices de rentabilité d’un abonnement : équivalent API (Claude) et inutilisation, avec leur info-bulle.
    private func hints(for key: String, _ payment: UsageJournal.Payment) -> [(text: String, help: String)] {
        guard let arbitrage, payment.monthly > 0 else { return [] }
        var hints: [(String, String)] = []
        if key == BuiltinProvider.claude.rawValue,
           let equivalent = Arbitrage.equivalent(arbitrage.monthly, payment: payment) {
            var text = equivalent.text
            if let ratio = equivalent.ratio { text += " · ×" + ratio.formatted(.number.precision(.fractionLength(ratio < 10 ? 1 : 0)).locale(Values.locale)) }
            hints.append((text, Arbitrage.Equivalent.help(ApiPrices.claudeDate)))
        }
        if Provider(rawValue: key) != nil,
           let idle = Arbitrage.idle(budget.journal.samples.filter { $0.provider == key }, now: Date()) {
            hints.append((idle.text, idle.help))
        }
        return hints
    }

    @ViewBuilder private func line(_ key: String, _ payment: UsageJournal.Payment, peak: UsageJournal.Peak?,
                                   hints: [(text: String, help: String)]) -> some View {
        let followsUsage = compact && peak != nil
        let expanded = budget.expandedCompactPeaks.contains(key)
        VStack(alignment: .leading, spacing: 3) {
            if followsUsage {
                HStack(spacing: 8) {
                    Button {
                        if expanded { budget.expandedCompactPeaks.remove(key) }
                        else { budget.expandedCompactPeaks.insert(key) }
                    } label: {
                        paymentLabel(key, payment, disclosure: true, expanded: expanded)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? L10n.tr("Suivi déplié", en: "Usage expanded") : L10n.tr("Suivi replié", en: "Usage collapsed"))
                    .help(L10n.tr("Suivi de l’usage sur les quatre dernières semaines", en: "Usage over the last four weeks"))
                    Button { open(.subscription(key)) } label: {
                        Image(systemName: "arrow.up.right.square").accessibilityHidden(true).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("Détail du paiement", en: "Payment details"))
                    .help(L10n.tr("Ouvrir le détail du paiement", en: "Open payment details"))
                }
            } else {
                Button { open(.subscription(key)) } label: { paymentLabel(key, payment) }
                    .buttonStyle(.plain)
                    .help(payment.plan ?? "")
            }
            ForEach(hints.indices, id: \.self) { index in
                Text(hints[index].text)
                    .font(.caption2).monospacedDigit().foregroundStyle(.blue)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
                    .help(hints[index].help)
            }
            if let peak, !compact || expanded {
                Text(peak.text)
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
                    .help(UsageJournal.Peak.help)
            }
        }
    }

    private func paymentLabel(_ key: String, _ payment: UsageJournal.Payment, disclosure: Bool = false, expanded: Bool = false) -> some View {
        HStack(spacing: 6) {
            SubscriptionIcon(key: key, size: 14, compact: compact).panelLogoStyle()
            Text(budget.name(of: key)).lineLimit(1)
            if let plan = payment.plan, !plan.isEmpty { PlanBadge(text: plan) }
            if disclosure {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            Text(Budget.price(payment.amount, payment.currency) + (payment.annual ? L10n.tr("/an", en: "/yr") : L10n.tr("/mois", en: "/mo")))
                .monospacedDigit().fixedSize()
        }
        .font(.caption).contentShape(Rectangle())
    }
}

struct SubscriptionIcon: View {
    let key: String
    var size: CGFloat = 16
    var compact = false

    var body: some View {
        if let provider = Provider(rawValue: key) {
            ProviderLogo(provider: provider, size: size, compact: compact)
        } else {
            Image(systemName: "creditcard").resizable().aspectRatio(contentMode: .fit)
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// Paiement d’un abonnement et forfaits du catalogue.
struct SubscriptionDetail: View {
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var budget: BudgetModel
    let key: String
    var removed: () -> Void = {}

    var body: some View {
        let payment = budget.payment(key)
        let detected = budget.detectedPlan(key)
        let plan = payment?.plan ?? detected
        let current = budget.offer(key, named: plan)
        VStack(alignment: .leading, spacing: 8) {
            Card {
                if budget.editing == key {
                    PaymentEditor(budget: budget, key: key, removed: removed)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plan ?? L10n.tr("Forfait à renseigner", en: "Plan to confirm")).font(.headline)
                            Text(payment.map {
                                L10n.tr("Paiement confirmé · ", en: "Payment confirmed · ") + Budget.price($0.amount, $0.currency) + ($0.annual ? L10n.tr("/an", en: "/yr") : L10n.tr("/mois", en: "/mo"))
                            } ?? (detected == nil ? L10n.tr("Aucun paiement confirmé", en: "No confirmed payment") : L10n.tr("Forfait détecté · prix à confirmer", en: "Plan detected · confirm price")))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button(payment == nil ? L10n.tr("Ajouter", en: "Add") : L10n.tr("Modifier", en: "Edit")) { budget.startEditing(key) }.controlSize(.small)
                    }
                    if key == BuiltinProvider.codex.rawValue, let plan, Budget.planKey(plan) == "pro" {
                        Text(L10n.tr("Palier Pro à préciser pour comparer les prix.", en: "Specify the Pro tier to compare prices.")).foregroundStyle(.secondary)
                    }
                    if let payment { notes(payment, detected: detected, current: current) }
                }
            }
            if let list = budget.plans.catalog[key] { comparison(list, payment: payment, current: current) }
        }
        .font(.caption)
    }

    @ViewBuilder private func notes(_ payment: UsageJournal.Payment, detected: String?, current: PlanOffer?) -> some View {
        if payment.annual { Text(L10n.tr("Soit \(Budget.price(payment.monthly, payment.currency)) par mois", en: "Equivalent to \(Budget.price(payment.monthly, payment.currency)) per month")).foregroundStyle(.secondary) }
        if let date = payment.due { Text(L10n.tr("Prochaine échéance · ", en: "Next payment · ") + Budget.date(date)) }
        if let date = payment.offerEnd {
            let over = payment.isOfferOver()
            let end = Budget.date(date)
            Text(over ? L10n.tr("Offre terminée · prix à revoir depuis le \(end)", en: "Offer ended on \(end) · check price")
                 : L10n.tr("Offre valable jusqu’au \(end)", en: "Offer valid until \(end)"))
                .foregroundStyle(over ? Color.orange : Color.secondary)
        }
        if let detected, let known = payment.detected ?? payment.plan,
           Budget.planKey(detected) != Budget.planKey(known),
           payment.plan.map({ Budget.planKey($0) != Budget.planKey(detected) }) ?? true {
            Text(L10n.tr("Nouveau forfait détecté · ", en: "New plan detected · ") + detected).foregroundStyle(.orange)
        }
        if let before = payment.publicPrice, let current, before != current.price || payment.publicCurrency != current.currency {
            Text(L10n.tr("Tarif public modifié · paiement à vérifier", en: "List price changed · check payment")).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func comparison(_ list: PlanList, payment: UsageJournal.Payment?, current: PlanOffer?) -> some View {
        let offers = Budget.compared(list, students: budget.students, current: current)
        let studentPrices = budget.students && offers.first?.student != nil
        HStack(alignment: .firstTextBaseline) {
            Text(L10n.tr("Comparer les forfaits", en: "Compare plans")).font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            Text(studentPrices ? L10n.tr("Prix étudiant mensuel", en: "Monthly student price") : L10n.tr("Prix public mensuel", en: "Monthly list price")).foregroundStyle(.secondary)
        }
        ForEach(offers) { offer in
            let student = budget.students ? offer.student : nil
            let price = student ?? offer.price
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(offer.name).fontWeight(.semibold)
                    if offer.id == current?.id { Text(L10n.tr("Forfait actuel", en: "Current plan")).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    Text(Budget.price(price, offer.currency) + L10n.tr("/mois", en: "/mo")).monospacedDigit()
                }
                Text(offer.localizedBenefit).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if budget.students, let condition = offer.localizedCondition {
                    Text(condition).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if offer.id != current?.id {
                    if let gap = Budget.gap(price, offer.currency, paid: payment, free: current?.price == 0) {
                        Text((student == nil ? L10n.tr("Écart au prix public · ", en: "Difference from list price · ") : L10n.tr("Écart au tarif étudiant · ", en: "Difference from student price · ")) + gap)
                    } else if let payment, payment.currency != offer.currency {
                        Text(L10n.tr("Paiement en \(payment.currency) · comparaison dans deux devises", en: "Payment in \(payment.currency) · prices use different currencies"))
                    }
                }
            }
            Divider()
        }
        if let url = URL(string: list.source) {
            Link(L10n.tr("Tarifs officiels · vérifiés le ", en: "Official pricing · checked ") + Budget.date(list.verified), destination: url)
        }
        Text(PriceCheck.providers.contains(key) ? L10n.tr("Prix revérifiés chaque semaine sur la page officielle", en: "Prices checked weekly against the official page")
             : L10n.tr("Tarifs relevés à la main", en: "Prices checked by hand"))
            .foregroundStyle(.secondary)
        if key == BuiltinProvider.antigravity.rawValue, budget.students {
            Link(L10n.tr("Conditions des offres étudiantes Google", en: "Google student offer terms"), destination: URL(string: "https://one.google.com/ai-student")!)
        }
    }
}

struct PaymentEditor: View {
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var budget: BudgetModel
    let key: String
    var saved: (String) -> Void = { _ in }
    var removed: () -> Void = {}

    var body: some View {
        let offers = budget.plans.catalog[key]?.offers ?? []
        let offer = budget.offer(key, named: budget.draft.plan)
        VStack(alignment: .leading, spacing: 6) {
            if key == BudgetModel.new {
                TextField(L10n.tr("Nom de l’abonnement", en: "Subscription name"), text: $budget.customName)
                if !budget.customName.isEmpty && budget.customKey == nil {
                    Text(L10n.tr("Cet abonnement existe déjà.", en: "This subscription already exists.")).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField(L10n.tr("Nom du forfait (facultatif)", en: "Plan name (optional)"), text: $budget.draft.plan)
                if !offers.isEmpty {
                    Menu(L10n.tr("Forfaits", en: "Plans")) {
                        ForEach(offers) { offer in Button(offer.name) { budget.choose(offer, for: key) } }
                    }
                    .fixedSize()
                }
            }
            HStack {
                TextField(L10n.tr("Montant payé", en: "Amount paid"), text: $budget.draft.amount).accessibilityLabel(L10n.tr("Montant payé", en: "Amount paid"))
                Picker(L10n.tr("Devise", en: "Currency"), selection: $budget.draft.currency) {
                    ForEach(currencies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
                Picker(L10n.tr("Période", en: "Billing period"), selection: $budget.draft.annual) {
                    Text(L10n.tr("par mois", en: "per month")).tag(false)
                    Text(L10n.tr("par an", en: "per year")).tag(true)
                }
                .labelsHidden().fixedSize()
            }
            if !budget.draft.amount.isEmpty && budget.draft.value == nil {
                Text(L10n.tr("Montant attendu : chiffres, deux décimales au plus.", en: "Enter a number with up to two decimal places.")).foregroundStyle(.orange)
            }
            if let offer {
                HStack {
                    suggestion(L10n.tr("Prix catalogue", en: "List price"), offer.price, offer.currency)
                    if budget.students, let student = offer.student, student != offer.price {
                        suggestion(L10n.tr("Tarif étudiant", en: "Student price"), student, offer.currency)
                    }
                }
            }
            optionalDate(L10n.tr("Prochaine échéance", en: "Next payment"), $budget.draft.due)
            optionalDate(L10n.tr("Fin de l’offre", en: "Offer end"), $budget.draft.offerEnd)
            if let offer, let value = budget.draft.value, budget.draft.offerEnd == nil, value < offer.price,
               value == 0 || (!budget.draft.annual && offer.currency == budget.draft.currency) {
                Text(L10n.tr("Si ce prix est temporaire, indique sa date de fin dès que tu la connais.", en: "If this price is temporary, enter its end date when you know it."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if budget.payment(key) != nil {
                    Button(L10n.tr("Effacer", en: "Remove")) { budget.remove(key); removed() }.help(L10n.tr("Retirer ce paiement du budget", en: "Remove this payment from the budget"))
                }
                Spacer()
                Button(L10n.tr("Annuler", en: "Cancel")) { budget.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Enregistrer", en: "Save")) { if let destination = budget.save() { saved(destination) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!budget.canSave)
            }
        }
        .font(.caption).controlSize(.small).textFieldStyle(.roundedBorder)
    }

    private var currencies: [String] {
        Budget.currencies.contains(budget.draft.currency) ? Budget.currencies : Budget.currencies + [budget.draft.currency]
    }

    private func suggestion(_ title: String, _ amount: Double, _ currency: String) -> some View {
        let price = Budget.price(amount, currency) + L10n.tr("/mois", en: "/mo")
        return Button("\(title) · \(price)") { budget.suggest(amount, currency) }.buttonStyle(.link)
    }

    private func optionalDate(_ title: String, _ date: Binding<Date?>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date.wrappedValue != nil },
                                        set: { date.wrappedValue = $0 ? Date() : nil }))
                .toggleStyle(.checkbox)
            if date.wrappedValue != nil {
                DatePicker(title, selection: Binding(get: { date.wrappedValue ?? Date() },
                                                     set: { date.wrappedValue = $0 }), displayedComponents: .date)
                    .labelsHidden().environment(\.locale, Values.locale)
            }
        }
    }
}
