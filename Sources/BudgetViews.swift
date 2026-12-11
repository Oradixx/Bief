// Interface du budget : carte « Mon budget », détail d’un abonnement et saisie du paiement.
// Pas de @State : certaines installations de swiftc sans Xcode ne fournissent pas sa macro.

import SwiftUI

struct BudgetCard: View {
    @ObservedObject var budget: BudgetModel
    let open: (SettingsPane) -> Void
    var compact = false

    var body: some View {
        let payments = budget.journal.payments
        Card(compact: compact) {
            Button { budget.cardExpanded.toggle() } label: {
                HStack {
                    Label { Text("Mon budget") } icon: { Image(systemName: "wallet.pass").panelLogoStyle() }
                        .font(compact ? .body.weight(.semibold) : .headline)
                    Spacer(minLength: 4)
                    Text(budget.total).font(.caption).monospacedDigit()
                    Image(systemName: budget.cardExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(budget.cardExpanded ? "Déplié" : "Replié")
            if payments.values.contains(where: { $0.isOfferOver() }) {
                Text("Offre terminée · budget à revoir").font(.caption).foregroundStyle(.orange)
            }
            if budget.cardExpanded {
                Divider()
                if payments.isEmpty {
                    Text("Aucun paiement confirmé").font(.caption).foregroundStyle(.secondary)
                }
                let keys = budget.keys.filter { payments[$0] != nil }
                let paidProviders = Set(keys.filter { key in
                    (payments[key]?.amount ?? 0) > 0 && Provider(rawValue: key) != nil
                })
                let peaks = budget.journal.subscriptionPeaks(for: paidProviders, now: Date())
                VStack(alignment: .leading, spacing: compact ? 5 : 8) {
                    ForEach(keys, id: \.self) { line($0, payments[$0]!, peak: peaks[$0]) }
                }
                Divider()
                Button { open(.overview) } label: {
                    HStack {
                        Label("Réglages des abonnements", systemImage: "gearshape")
                        Spacer()
                        Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                    }
                    .font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func line(_ key: String, _ payment: UsageJournal.Payment, peak: UsageJournal.Peak?) -> some View {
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
                    .accessibilityValue(expanded ? "Suivi déplié" : "Suivi replié")
                    .help("Suivi de l’usage sur les quatre dernières semaines")
                    Button { open(.subscription(key)) } label: {
                        Image(systemName: "arrow.up.right.square").accessibilityHidden(true).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Détail du paiement")
                    .help("Ouvrir le détail du paiement")
                }
            } else {
                Button { open(.subscription(key)) } label: { paymentLabel(key, payment) }
                    .buttonStyle(.plain)
                    .help(payment.plan ?? "")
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
            Text(Budget.price(payment.amount, payment.currency) + (payment.annual ? "/an" : "/mois"))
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
                            Text(plan ?? "Forfait à renseigner").font(.headline)
                            Text(payment.map {
                                "Paiement confirmé · " + Budget.price($0.amount, $0.currency) + ($0.annual ? "/an" : "/mois")
                            } ?? (detected == nil ? "Aucun paiement confirmé" : "Forfait détecté · prix à confirmer"))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button(payment == nil ? "Ajouter" : "Modifier") { budget.startEditing(key) }.controlSize(.small)
                    }
                    if key == BuiltinProvider.codex.rawValue, let plan, Budget.planKey(plan) == "pro" {
                        Text("Palier Pro à préciser pour comparer les prix.").foregroundStyle(.secondary)
                    }
                    if let payment { notes(payment, detected: detected, current: current) }
                }
            }
            if let list = budget.plans.catalog[key] { comparison(list, payment: payment, current: current) }
        }
        .font(.caption)
    }

    @ViewBuilder private func notes(_ payment: UsageJournal.Payment, detected: String?, current: PlanOffer?) -> some View {
        if payment.annual { Text("Soit \(Budget.price(payment.monthly, payment.currency)) par mois").foregroundStyle(.secondary) }
        if let date = payment.due { Text("Prochaine échéance · " + Budget.date(date)) }
        if let date = payment.offerEnd {
            let over = payment.isOfferOver()
            Text((over ? "Offre terminée · prix à revoir depuis le " : "Offre valable jusqu’au ") + Budget.date(date))
                .foregroundStyle(over ? Color.orange : Color.secondary)
        }
        if let detected, let known = payment.detected ?? payment.plan,
           Budget.planKey(detected) != Budget.planKey(known),
           payment.plan.map({ Budget.planKey($0) != Budget.planKey(detected) }) ?? true {
            Text("Nouveau forfait détecté · " + detected).foregroundStyle(.orange)
        }
        if let before = payment.publicPrice, let current, before != current.price || payment.publicCurrency != current.currency {
            Text("Tarif public modifié · paiement à vérifier").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func comparison(_ list: PlanList, payment: UsageJournal.Payment?, current: PlanOffer?) -> some View {
        let offers = Budget.compared(list, students: budget.students, current: current)
        let studentPrices = budget.students && offers.first?.student != nil
        HStack(alignment: .firstTextBaseline) {
            Text("Comparer les forfaits").font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            Text(studentPrices ? "Prix étudiant mensuel" : "Prix public mensuel").foregroundStyle(.secondary)
        }
        ForEach(offers) { offer in
            let student = budget.students ? offer.student : nil
            let price = student ?? offer.price
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(offer.name).fontWeight(.semibold)
                    if offer.id == current?.id { Text("Forfait actuel").foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    Text(Budget.price(price, offer.currency) + "/mois").monospacedDigit()
                }
                Text(offer.perks).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if budget.students, let condition = offer.condition {
                    Text(condition).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if offer.id != current?.id {
                    if let gap = Budget.gap(price, offer.currency, paid: payment, free: current?.price == 0) {
                        Text((student == nil ? "Écart au prix public · " : "Écart au tarif étudiant · ") + gap)
                    } else if let payment, payment.currency != offer.currency {
                        Text("Paiement en \(payment.currency) · comparaison dans deux devises")
                    }
                }
            }
            Divider()
        }
        if let url = URL(string: list.source) {
            Link("Tarifs officiels · vérifiés le " + Budget.date(list.verified), destination: url)
        }
        Text(PriceCheck.providers.contains(key) ? "Prix revérifiés chaque semaine sur la page officielle"
             : "Tarifs relevés à la main")
            .foregroundStyle(.secondary)
        if key == BuiltinProvider.antigravity.rawValue, budget.students {
            Link("Conditions des offres étudiantes Google", destination: URL(string: "https://one.google.com/ai-student")!)
        }
    }
}

struct PaymentEditor: View {
    @ObservedObject var budget: BudgetModel
    let key: String
    var saved: (String) -> Void = { _ in }
    var removed: () -> Void = {}

    var body: some View {
        let offers = budget.plans.catalog[key]?.offers ?? []
        let offer = budget.offer(key, named: budget.draft.plan)
        VStack(alignment: .leading, spacing: 6) {
            if key == BudgetModel.new {
                TextField("Nom de l’abonnement", text: $budget.customName)
                if !budget.customName.isEmpty && budget.customKey == nil {
                    Text("Cet abonnement existe déjà.").foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("Nom du forfait (facultatif)", text: $budget.draft.plan)
                if !offers.isEmpty {
                    Menu("Forfaits") {
                        ForEach(offers) { offer in Button(offer.name) { budget.choose(offer, for: key) } }
                    }
                    .fixedSize()
                }
            }
            HStack {
                TextField("Montant payé", text: $budget.draft.amount).accessibilityLabel("Montant payé")
                Picker("Devise", selection: $budget.draft.currency) {
                    ForEach(currencies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
                Picker("Période", selection: $budget.draft.annual) {
                    Text("par mois").tag(false)
                    Text("par an").tag(true)
                }
                .labelsHidden().fixedSize()
            }
            if !budget.draft.amount.isEmpty && budget.draft.value == nil {
                Text("Montant attendu : chiffres, deux décimales au plus.").foregroundStyle(.orange)
            }
            if let offer {
                HStack {
                    suggestion("Prix catalogue", offer.price, offer.currency)
                    if budget.students, let student = offer.student, student != offer.price {
                        suggestion("Tarif étudiant", student, offer.currency)
                    }
                }
            }
            optionalDate("Prochaine échéance", $budget.draft.due)
            optionalDate("Fin de l’offre", $budget.draft.offerEnd)
            if let offer, let value = budget.draft.value, budget.draft.offerEnd == nil, value < offer.price,
               value == 0 || (!budget.draft.annual && offer.currency == budget.draft.currency) {
                Text("Si ce prix est temporaire, indique sa date de fin dès que tu la connais.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if budget.payment(key) != nil {
                    Button("Effacer") { budget.remove(key); removed() }.help("Retirer ce paiement du budget")
                }
                Spacer()
                Button("Annuler") { budget.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Enregistrer") { if let destination = budget.save() { saved(destination) } }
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
        Button("\(title) · \(Budget.price(amount, currency))/mois") { budget.suggest(amount, currency) }.buttonStyle(.link)
    }

    private func optionalDate(_ title: String, _ date: Binding<Date?>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date.wrappedValue != nil },
                                        set: { date.wrappedValue = $0 ? Date() : nil }))
                .toggleStyle(.checkbox)
            if date.wrappedValue != nil {
                DatePicker(title, selection: Binding(get: { date.wrappedValue ?? Date() },
                                                     set: { date.wrappedValue = $0 }), displayedComponents: .date)
                    .labelsHidden().environment(\.locale, Values.french)
            }
        }
    }
}
