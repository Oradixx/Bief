// Budget des abonnements : paiements confirmés par la personne (`payments.json`, par fournisseur ou « custom/<nom> »),
// comparés aux forfaits du catalogue. Aucun montant n’est prérempli.

import Combine
import Foundation

struct PaymentDraft: Equatable {
    var plan = ""
    var amount = ""
    var currency = "EUR"
    var annual = false
    var due: Date?
    var offerEnd: Date?

    var value: Double? { UsageJournal.Payment.amount(from: amount) }
}

enum Budget {
    static let customPrefix = "custom/"
    static let currencies = ["EUR", "USD", "GBP", "CHF", "CAD"]

    /// Devise de saisie des paiements : réglage « preferredCurrency » s’il est dans la liste, sinon devise de la
    /// région du Mac si elle l’est, sinon l’euro.
    static func currency(setting: String?, region: String?) -> String {
        if let setting, currencies.contains(setting) { return setting }
        if let region, currencies.contains(region) { return region }
        return "EUR"
    }

    static func price(_ amount: Double, _ currency: String) -> String {
        amount.formatted(.currency(code: currency).locale(Values.locale)
            .precision(.fractionLength(amount.rounded() == amount ? 0 : 2)))
    }

    static func number(_ amount: Double) -> String { amount.formatted(.number.locale(Values.locale).grouping(.never)) }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().locale(Values.locale))
    }

    /// Total mensuel confirmé, une somme par devise : aucune conversion.
    static func total(_ payments: [UsageJournal.Payment]) -> String {
        guard !payments.isEmpty else { return L10n.tr("À configurer", en: "To configure") }
        let groups = Dictionary(grouping: payments.filter { $0.amount > 0 }, by: \.currency)
        guard !groups.isEmpty else { return L10n.tr("Gratuit", en: "Free") }
        return groups.keys.sorted().map { currency in
            price(groups[currency]!.reduce(0) { $0 + $1.monthly }, currency) + L10n.tr("/mois", en: "/mo")
        }.joined(separator: " · ")
    }

    private static let subscriptionNames: [BuiltinProvider: String] = [
        .codex: "ChatGPT", .antigravity: "Google AI", .mistral: "Mistral",
    ]

    private static let planPrefixPattern: String = {
        let aliases = subscriptionNames.values.compactMap { $0.split(separator: " ").first?.lowercased() }
        let prefixes = Set(BuiltinProvider.allCases.map(\.rawValue) + aliases)
        return "^(" + prefixes.sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")[ -]+"
    }()

    /// Forme comparable d’un nom de forfait : « Kiro Pro+ » et « pro-plus » se reconnaissent.
    static func planKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Values.french)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: planPrefixPattern, with: "",
                                  options: .regularExpression)
            .replacingOccurrences(of: "+", with: "plus").filter { $0.isLetter || $0.isNumber }
    }

    static func offer(named name: String?, in list: PlanList?) -> PlanOffer? {
        guard let name, !name.isEmpty, let offers = list?.offers else { return nil }
        func match(_ label: String) -> PlanOffer? {
            let key = planKey(label)
            return offers.first { planKey($0.id) == key || planKey($0.name) == key }
        }
        // « Student » est parfois un forfait distinct : le libellé complet d'abord, puis sans la mention.
        return match(name) ?? match(name.replacingOccurrences(
            of: #"(?i)[ (]+(?:student|étudiante?)\)?\s*$"#, with: "", options: .regularExpression))
    }

    static func isStudentOnly(_ offer: PlanOffer) -> Bool {
        offer.studentOnly == true || ["student", "students", "etudiant", "etudiants"].contains(planKey(offer.id))
    }

    /// Offres à comparer : les offres à tarif étudiant quand on les demande, sinon toutes sauf celles réservées aux
    /// étudiants (le forfait actuel reste visible).
    static func compared(_ list: PlanList, students: Bool, current: PlanOffer?) -> [PlanOffer] {
        if students {
            let discounted = list.offers.filter { $0.student != nil }
            if !discounted.isEmpty { return discounted }
        }
        return list.offers.filter { !isStudentOnly($0) || $0.id == current?.id }
    }

    /// Écart mensuel avec ce qui est payé ; `nil` quand la comparaison demanderait une conversion.
    static func gap(_ price: Double, _ currency: String, paid: UsageJournal.Payment?, free: Bool) -> String? {
        guard let base = paid?.monthly ?? (free ? 0 : nil),
              base == 0 || price == 0 || currency == paid?.currency else { return nil }
        let difference = price - base
        if abs(difference) < 0.005 { return L10n.tr("Sans surcoût mensuel", en: "No extra monthly cost") }
        return (difference > 0 ? "+" : "−")
            + self.price(abs(difference), price == 0 ? paid?.currency ?? currency : currency) + L10n.tr("/mois", en: "/mo")
    }

    /// Nom commercial de l’abonnement.
    static func name(of key: String, in catalog: [String: PlanList]) -> String {
        if key.hasPrefix(customPrefix) { return String(key.dropFirst(customPrefix.count)) }
        let subscription = BuiltinProvider(rawValue: key).flatMap { subscriptionNames[$0] }
        return subscription ?? Provider(rawValue: key)?.name ?? catalog[key]?.name ?? key
    }
}

/// État commun à la carte du budget et à l’éditeur. Réglage « studentOffers » : comparer les tarifs étudiants.
@MainActor
final class BudgetModel: ObservableObject {
    let journal: UsageJournal
    let plans: PlanStore
    /// Forfait annoncé par le client d’un fournisseur suivi.
    var detectedPlan: (String) -> String? = { _ in nil }
    /// Fournisseurs suivis : proposés même sans tarif au catalogue.
    var following: () -> [String] = { [] }

    @Published var students: Bool { didSet { defaults.set(students, forKey: "studentOffers") } }
    /// Devise des nouveaux paiements ; les paiements enregistrés ne sont pas convertis.
    @Published var preferredCurrency: String { didSet { defaults.set(preferredCurrency, forKey: "preferredCurrency") } }
    @Published var cardExpanded = false
    @Published var expandedCompactPeaks: Set<String> = []
    @Published var draft = PaymentDraft()
    @Published var customName = ""
    @Published private(set) var editing: String?  // clé en cours de saisie ; « + » : nouvel abonnement

    static let new = "+"

    private let defaults: UserDefaults
    private var observers: [AnyCancellable] = []

    init(journal: UsageJournal, plans: PlanStore, defaults: UserDefaults = .standard) {
        self.journal = journal
        self.plans = plans
        self.defaults = defaults
        students = defaults.bool(forKey: "studentOffers")
        preferredCurrency = Budget.currency(setting: defaults.string(forKey: "preferredCurrency"),
                                            region: Locale.current.currency?.identifier)
        observers = [journal.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                     plans.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }

    func name(of key: String) -> String { Budget.name(of: key, in: plans.catalog) }

    /// Abonnements connus (catalogue, paiements et ceux que `following` ajoute), par nom.
    var keys: [String] {
        Set(plans.catalog.keys).union(journal.payments.keys).union(following()).sorted {
            name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending
        }
    }

    var total: String { Budget.total(Array(journal.payments.values)) }

    func payment(_ key: String) -> UsageJournal.Payment? { journal.payments[key] }

    func planName(_ key: String) -> String? { payment(key)?.plan ?? detectedPlan(key) }

    func offer(_ key: String, named name: String?) -> PlanOffer? { Budget.offer(named: name, in: plans.catalog[key]) }

    /// Clé d’un nouvel abonnement ; `nil` si le nom est vide ou déjà pris.
    var customKey: String? {
        let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !keys.contains(where: { self.name(of: $0).localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        return Budget.customPrefix + name
    }

    func startEditing(_ key: String) {
        var draft = PaymentDraft()
        let payment = payment(key)
        draft.plan = planName(key) ?? ""
        if let payment {
            draft.amount = Budget.number(payment.amount)
            draft.currency = payment.currency
            draft.annual = payment.annual
            draft.due = payment.due
            draft.offerEnd = payment.offerEnd
        } else {
            draft.currency = preferredCurrency
        }
        if key == Self.new { customName = "" }
        self.draft = draft
        editing = key
    }

    func cancel() { editing = nil }

    /// Choisir un forfait du catalogue remplit le montant vide ou issu du catalogue s’il est gratuit, dans la devise choisie
    /// ou celle déjà affichée.
    func choose(_ offer: PlanOffer, for key: String) {
        let previous = self.offer(key, named: draft.plan)
        let fromCatalog = previous != nil && previous?.price == draft.value && !draft.annual
            && (previous?.currency == draft.currency || previous?.price == 0)
        draft.plan = offer.name
        guard draft.value == nil || fromCatalog else { return }
        if offer.price == 0 {
            draft.amount = Budget.number(0)
            draft.annual = false
        } else if offer.currency == preferredCurrency || (fromCatalog && offer.currency == draft.currency) {
            suggest(offer.price, offer.currency)
        } else if fromCatalog {
            draft.amount = ""
            draft.currency = preferredCurrency
            draft.annual = false
        }
    }

    func suggest(_ amount: Double, _ currency: String) {
        draft.amount = Budget.number(amount)
        draft.currency = currency
        draft.annual = false
    }

    var canSave: Bool { draft.value != nil && (editing != Self.new || customKey != nil) }

    /// Rend la clé enregistrée.
    @discardableResult
    func save() -> String? {
        guard let key = editing, canSave, let amount = draft.value,
              let destination = key == Self.new ? customKey : key else { return nil }
        let name = draft.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        let offer = offer(destination, named: name)
        var payment = UsageJournal.Payment(amount: amount, currency: draft.currency, annual: draft.annual)
        payment.plan = name.isEmpty ? nil : name
        payment.due = draft.due
        payment.offerEnd = draft.offerEnd
        payment.detected = detectedPlan(destination) ?? self.payment(destination)?.detected
        payment.publicPrice = offer?.price
        payment.publicCurrency = offer?.currency
        journal.setPayment(payment, forKey: destination)
        editing = nil
        return destination
    }

    func remove(_ key: String) {
        journal.setPayment(nil, forKey: key)
        editing = nil
    }
}
