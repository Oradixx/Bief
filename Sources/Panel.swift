// Panneau de la barre des menus : onglet Essentiel (fournisseurs choisis, cartes des extensions, répartition des modèles,
// état du Mac) et onglet Abonnements (budget, autres fournisseurs, inutilisés).

import SwiftUI

enum PanelTab: Int, CaseIterable {
    case essential, subscriptions
    var name: String { self == .essential ? L10n.tr("Essentiel", en: "Essential") : L10n.tr("Abonnements", en: "Subscriptions") }
}

enum PanelLogoContrast: String, CaseIterable, Identifiable {
    case strong, discreet

    var id: String { rawValue }
    var name: String { self == .strong ? L10n.tr("Fort", en: "Strong") : L10n.tr("Discret", en: "Subtle") }
    var foreground: Color { self == .strong ? .primary : .secondary }
}

private struct PanelLogoContrastKey: EnvironmentKey {
    static let defaultValue = PanelLogoContrast.strong
}

extension EnvironmentValues {
    var panelLogoContrast: PanelLogoContrast {
        get { self[PanelLogoContrastKey.self] }
        set { self[PanelLogoContrastKey.self] = newValue }
    }
}

private struct PanelLogoStyle: ViewModifier {
    @Environment(\.panelLogoContrast) private var contrast

    func body(content: Content) -> some View {
        content.symbolRenderingMode(.monochrome).foregroundColor(contrast.foreground)
    }
}

extension View {
    func panelLogoStyle() -> some View { modifier(PanelLogoStyle()) }
}

struct PanelSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name).font(.caption).frame(width: 14, height: 14)
            .panelLogoStyle().accessibilityHidden(true)
    }
}

/// Préférences d’affichage du panneau et état du Mac.
@MainActor
final class PanelModel: ObservableObject {
    @Published var tab: PanelTab { didSet { defaults.set(tab.rawValue, forKey: "tab") } }
    @Published var compact: Bool { didSet { defaults.set(compact, forKey: "compactPanel") } }
    @Published var priorityOnly: Bool { didSet { defaults.set(priorityOnly, forKey: "priorityOnly") } }
    @Published var logoContrast: PanelLogoContrast {
        didSet { defaults.set(logoContrast.rawValue, forKey: "panelLogoContrast") }
    }
    @Published var showBudget: Bool { didSet { defaults.set(showBudget, forKey: "showBudget") } }
    /// Indices d’arbitrage : quota qui va se perdre, équivalent API, abonnement inutilisé.
    @Published var showArbitrage: Bool { didSet { defaults.set(showArbitrage, forKey: Arbitrage.settingKey) } }
    @Published var showMacStatus: Bool { didSet { defaults.set(showMacStatus, forKey: "showMacStatus") } }
    @Published var showTasksButton: Bool { didSet { defaults.set(showTasksButton, forKey: "showTasksButton") } }
    @Published private(set) var mac: MacStatus
    @Published var copied = false  // image du panneau copiée, signalée quelques secondes
    @Published private(set) var closedApps: [ClosedApp]
    private var cachedInstalledLaunchers: [(option: LauncherOption, url: URL)]?
    private let findClosedApps: @MainActor () -> [ClosedApp]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, mac: MacStatus = .current(),
         closedApps: (@MainActor () -> [ClosedApp])? = nil) {
        let find = closedApps ?? { ClosedApp.current(defaults: defaults, extensionLaunchers: ExtensionSlots.launchers) }
        findClosedApps = find
        self.closedApps = closedApps == nil ? [] : find()
        self.defaults = defaults
        tab = PanelTab(rawValue: defaults.integer(forKey: "tab")) ?? .essential
        compact = defaults.bool(forKey: "compactPanel")
        priorityOnly = defaults.bool(forKey: "priorityOnly")
        logoContrast = defaults.string(forKey: "panelLogoContrast").flatMap(PanelLogoContrast.init(rawValue:)) ?? .strong
        showBudget = defaults.object(forKey: "showBudget") as? Bool ?? true
        showArbitrage = defaults.object(forKey: Arbitrage.settingKey) as? Bool ?? true
        showMacStatus = defaults.object(forKey: "showMacStatus") as? Bool ?? true
        showTasksButton = defaults.object(forKey: "showTasksButton") as? Bool ?? true
        self.mac = mac
    }

    func refresh() {
        let status = MacStatus.current()
        if mac != status { mac = status }
        let apps = findClosedApps()
        if closedApps != apps { closedApps = apps }
    }

    func refreshInstalledLaunchers() {
        cachedInstalledLaunchers = LauncherCatalog.installedOptions(extensionLaunchers: ExtensionSlots.launchers)
            .map { ($0.option, $0.url) }
    }

    func installedLaunchers() -> [(option: LauncherOption, url: URL)] {
        if let cached = cachedInstalledLaunchers { return cached }
        refreshInstalledLaunchers()
        return cachedInstalledLaunchers ?? []
    }

    func isLauncherEnabled(_ id: String) -> Bool {
        LauncherCatalog.enabledIDs(defaults: defaults, extensionLaunchers: ExtensionSlots.launchers).contains(id)
    }

    func setLauncherEnabled(_ id: String, _ on: Bool) {
        objectWillChange.send()
        LauncherCatalog.setEnabled(id, on, defaults: defaults, extensionLaunchers: ExtensionSlots.launchers)
        refresh()
    }
}

struct QuotasPanel: View {
    @AppStorage("barStyle") private var barStyle = BarStyle.arc
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var accounts: Accounts
    @ObservedObject var shares: SharesModel
    @ObservedObject var budget: BudgetModel
    @ObservedObject var panel: PanelModel
    let open: (SettingsPane) -> Void
    var openTasks: () -> Void = {}
    /// Rendu destiné à être partagé : tout le contenu, sans boutons ni montants.
    var shared = false
    var contentHeightLimit = PanelLayout.contentLimit(visibleHeight: 750)
    @ObservedObject var localModels: LocalModelsStore = .shared

    private let spacing = PanelLayout.spacing

    var body: some View {
        let sections = panel.priorityOnly ? accounts.prioritySections() : accounts.sections
        let providers = panel.tab == .essential ? sections.essential : sections.others
        Group {
            if shared {
                VStack(alignment: .leading, spacing: spacing) {
                    heading(providers)
                    tabContent(providers)
                    macStatus
                    if panel.compact {
                        HStack {
                            Spacer()
                            readingAge(providers, now: Date())
                        }
                    }
                }
                .padding(PanelLayout.padding)
            } else {
                PanelLayout(heightLimit: contentHeightLimit, compact: panel.compact) {
                    heading(providers)
                    ScrollView { tabContent(providers) }
                    // L’alerte de chaleur ou de mémoire et les lanceurs restent visibles pendant le défilement.
                    VStack(alignment: .leading, spacing: spacing) {
                        macStatus
                        if panel.compact {
                            Divider()
                            HStack(spacing: 10) {
                                launchers
                                Spacer(minLength: 4)
                                TimelineView(.everyMinute) { context in
                                    readingAge(providers, now: context.date)
                                }
                                .layoutPriority(1)
                            }
                        } else {
                            launchers
                        }
                    }
                }
                .clipped()
            }
        }
        .frame(width: panel.compact ? PanelLayout.compactWidth : PanelLayout.width)
        .environment(\.panelLogoContrast, panel.logoContrast)
        .environment(\.locale, languageStore.locale)
    }

    @ViewBuilder private var macStatus: some View {
        if panel.tab == .essential && panel.showMacStatus {
            if !shared, let macStatus = ExtensionSlots.panelMacStatus {
                macStatus(panel.mac)
            } else if shared || !localModels.shouldShowCard {
                MacStatusLine(status: panel.mac)
            }
        }
    }

    @ViewBuilder private var launchers: some View {
        if !panel.closedApps.isEmpty { LaunchersRow(apps: panel.closedApps, compact: panel.compact, opened: panel.refresh) }
    }

    @ViewBuilder private func readingAge(_ providers: [Provider], now: Date) -> some View {
        if let age = accounts.readingAge(of: providers, now: now) {
            HStack(spacing: 3) {
                if age.old {
                    Image(systemName: "clock.badge.exclamationmark").accessibilityHidden(true)
                }
                Text(age.text).lineLimit(1).fixedSize()
            }
            .font(.caption)
            .foregroundStyle(age.old ? Color.orange : Color.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(age.old ? L10n.tr("\(age.text), ancien relevé", en: "\(age.text), stale reading") : age.text)
        }
    }

    private func heading(_ providers: [Provider]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            header(providers)
            CapsulePicker(options: PanelTab.allCases.map { (value: $0, label: $0.name) }, selection: $panel.tab, wide: true)
        }
    }

    private func header(_ providers: [Provider]) -> some View {
        HStack(spacing: panel.compact ? 10 : nil) {
            Text(AppIdentity.name).font(.headline).lineLimit(1)
            if panel.copied && !shared {
                Label(L10n.tr("Image copiée", en: "Image copied"), systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            } else if !panel.compact {
                if shared {
                    readingAge(providers, now: Date())
                } else {
                    TimelineView(.everyMinute) { context in
                        readingAge(providers, now: context.date)
                    }
                }
            }
            Spacer()
            if !shared {
                HStack(spacing: 4) {
                    if panel.showTasksButton {
                        Button(action: openTasks) {
                            Image(systemName: "checklist").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("Tâches par projet", en: "Project tasks"))
                        .accessibilityLabel(L10n.tr("Tâches par projet", en: "Project tasks"))
                    }
                    if !panel.compact {
                        Button { DispatchQueue.main.async { copyPicture() } } label: {
                            Image(systemName: "camera").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("Copier une image du panneau", en: "Copy panel image")).accessibilityLabel(L10n.tr("Copier une image du panneau", en: "Copy panel image"))
                    }
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("Actualiser les quotas", en: "Refresh quotas")).accessibilityLabel(L10n.tr("Actualiser les quotas", en: "Refresh quotas"))
                    Button { open(.display) } label: {
                        Image(systemName: "gearshape").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("Réglages", en: "Settings")).accessibilityLabel(L10n.tr("Réglages", en: "Settings"))
                    Menu {
                        Button(L10n.tr("Actualiser les quotas", en: "Refresh quotas"), action: refresh)
                        Button(L10n.tr("Tâches par projet…", en: "Project tasks…"), action: openTasks)
                        Picker(L10n.tr("Style de la barre", en: "Menu bar style"), selection: $barStyle) {
                            ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
                        }
                        Toggle("Compact", isOn: $panel.compact)
                        Toggle(L10n.tr("Quotas prioritaires", en: "Priority quotas"), isOn: $panel.priorityOnly)
                        Button(L10n.tr("Copier une image du panneau", en: "Copy panel image")) { DispatchQueue.main.async { copyPicture() } }
                        Divider()
                        Button(L10n.tr("Quitter \(AppIdentity.name)", en: "Quit \(AppIdentity.name)")) { ExtensionSlots.quit() }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Actions")
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private func tabContent(_ providers: [Provider]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            switch panel.tab {
            case .essential: essential(providers)
            case .subscriptions: subscriptions(providers)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func refresh() {
        accounts.discover()
        accounts.monitored.forEach(accounts.refresh)
        if ExtensionSlots.usesBuiltinLocalModels { localModels.refresh() }
    }

    private func copyPicture() {
        var picture = self
        picture.shared = true
        guard PanelPicture.copy(picture, appearance: NSApp.effectiveAppearance) else { return }
        panel.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [panel] in panel.copied = false }
    }

    @ViewBuilder private func essential(_ providers: [Provider]) -> some View {
        if accounts.monitored.isEmpty {
            Text(L10n.tr("Quel quota veux-tu suivre ?", en: "Which quota do you want to track?")).font(.title3.bold())
            Button(L10n.tr("Choisir un fournisseur…", en: "Choose a provider…")) { open(.providers) }
        } else if panel.priorityOnly && providers.isEmpty {
            Card(compact: panel.compact) {
                Text(L10n.tr("Aucun quota prioritaire", en: "No priority quotas")).fontWeight(.medium)
                Text(L10n.tr("Les limites à risque d’épuisement ou à finir avant renouvellement apparaîtront ici automatiquement.",
                             en: "Limits at risk of running out or with unused quota before reset will appear here automatically."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else if panel.compact && panel.priorityOnly {
            TimelineView(.everyMinute) { compactPriorityCard(providers, now: $0.date) }
        } else {
            ForEach(providers) { card($0) }
        }
        ForEach(ExtensionSlots.panelCards.indices, id: \.self) {
            ExtensionSlots.panelCards[$0](PanelCardContext(shared: shared, compact: panel.compact,
                                                          showMacStatus: panel.showMacStatus))
        }
        if !shared && localModels.shouldShowCard {
            LocalModelsCard(model: localModels, mac: panel.mac, compact: panel.compact, showMacStatus: panel.showMacStatus)
        }
        if shares.shown { SharesCard(model: shares, shared: shared, compact: panel.compact) }
    }

    private func compactPriorityCard(_ providers: [Provider], now: Date) -> some View {
        let items: [(id: String, provider: Provider, quota: Quota, priority: QuotaPriority, used: Double, rank: Int)] =
            providers.enumerated().flatMap { pOffset, provider in
                Essentials.essentialLimits(for: provider, in: accounts.readings[provider]?.value.limits ?? []).enumerated().compactMap { qOffset, quota in
                    guard let priority = BarMetrics.priority(quota, now: now) else { return nil }
                    let used = Forecast.used(quota, now: now) ?? 0
                    return (provider.rawValue + "/" + quota.id, provider, quota, priority, used, -(pOffset * 100 + qOffset))
                }
            }
            .sorted {
                ($0.priority.isRisk ? 1 : 0, $0.priority.score, $0.used, $0.rank)
                    > ($1.priority.isRisk ? 1 : 0, $1.priority.score, $1.used, $1.rank)
            }
        return Card(compact: true) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().opacity(0.45) }
                    compactPriorityRow(provider: item.provider, quota: item.quota, priority: item.priority, now: now)
                }
            }
        }
    }

    private func compactPriorityRow(provider: Provider, quota: Quota, priority: QuotaPriority, now: Date) -> some View {
        let analysis = Forecast.analyze(quota, now: now, arbitrage: panel.showArbitrage && !shared)
        let message = Forecast.message(analysis.projection, now: now)
        let expiry = Forecast.expiry(quota, now: now)
        let used = analysis.used ?? 0
        let countdown = quota.reset.map { Forecast.countdown(to: $0, now: now) } ?? ""
        let periodLabel = quota.period ?? provider.compactTitle(for: quota) ?? quota.compactLabel.title
        let help = [
            "\(provider.name) · \(quota.title)",
            Forecast.help(analysis, message: message?.text),
            expiry
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ProviderLogo(provider: provider, size: 13, compact: true).panelLogoStyle()
                HStack(spacing: 4) {
                    Text(provider.compactName).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(periodLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: 90, alignment: .leading)
                QuotaBar(used: used, mark: analysis.paceMark, compact: true)
                    .frame(minWidth: 44, maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text(L10n.percent(Int(used.rounded())))
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(usageColor(used))
                    .lineLimit(1).fixedSize()
                    .frame(minWidth: 34, alignment: .trailing)
                Text(countdown)
                    .font(.caption2.weight(priority.isRisk ? .regular : .medium)).monospacedDigit()
                    .foregroundStyle(priority.isRisk ? (message?.warn == true ? Color.orange : Color.secondary) : Color.blue)
                    .lineLimit(1).fixedSize()
                    .frame(minWidth: 38, alignment: .trailing)
            }
            if case .toFinish = priority, let caption = expiry ?? analysis.useItOrLoseIt {
                HStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                    Text(caption).lineLimit(1)
                }
                .font(.caption2).foregroundStyle(.blue)
                .padding(.leading, 19)
            } else if let warning = message?.compactWarning {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text(warning).lineLimit(1)
                }
                .font(.caption2).foregroundStyle(.orange)
                .padding(.leading, 19)
            }
        }
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(provider.name), \(quota.title), \(L10n.percent(Int(used.rounded())))")
    }

    @ViewBuilder private func subscriptions(_ others: [Provider]) -> some View {
        let now = Date()
        let unused = others.filter { accounts.isUnused($0, now: now) }
        let antigravityOverflow: [Quota] = {
            guard !others.contains(.antigravity), accounts.enabled.contains(.antigravity), !accounts.isHidden(.antigravity),
                  let sample = accounts.readings[.antigravity] else { return [] }
            return Essentials.subscriptionOverflowLimits(for: .antigravity, in: sample.value.limits)
        }()
        // Les montants restent hors de l’image partagée.
        if panel.showBudget && !shared {
            BudgetCard(budget: budget, open: open, compact: panel.compact,
                       arbitrage: panel.showArbitrage ? ArbitrageInput(monthly: shares.monthly) : nil)
        }
        if !antigravityOverflow.isEmpty {
            card(.antigravity, limits: antigravityOverflow)
        }
        ForEach(others.filter { !unused.contains($0) }) { card($0) }
        if !unused.isEmpty {
            UnusedCard(providers: unused, accounts: accounts, compact: panel.compact)
        }
        if others.isEmpty && antigravityOverflow.isEmpty {
            Text(accounts.monitored.isEmpty ? L10n.tr("Aucun fournisseur suivi.", en: "No providers tracked.")
                 : L10n.tr("Tous tes fournisseurs affichés sont dans Essentiel (Réglages → Affichage).", en: "All visible providers are in Essential (Settings → Display)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ p: Provider, limits overrideLimits: [Quota]? = nil) -> some View {
        let sample = accounts.readings[p]
        let isOverflow = overrideLimits != nil
        let primary = !isOverflow && accounts.primary == p
        let displayedLimits: [Quota] = {
            if let overrideLimits { return overrideLimits }
            guard let sample else { return [] }
            let scoped = panel.tab == .essential ? Essentials.essentialLimits(for: p, in: sample.value.limits) : sample.value.limits
            return panel.priorityOnly && panel.tab == .essential ? BarMetrics.priorityQuotas(in: scoped, now: Date()) : scoped
        }()
        let trendQuota = primary && !shared ? TrendDisclosure.anchor(in: displayedLimits) : nil
        let fallbackPlan = shared ? nil : budget.payment(p.rawValue)?.plan
        let badge = isOverflow
            ? L10n.tr("Claude et GPT", en: "Claude & GPT")
            : (panel.compact
                ? p.compactBadge(in: sample?.value, fallbackPlan: fallbackPlan)
                : p.planBadge(in: sample?.value, fallbackPlan: fallbackPlan))
        return Card(compact: panel.compact) {
            let help = sample.map { readingHelp($0, provider: p) } ?? accounts.status(p)
            if panel.compact {
                CardHeader(title: p.compactName, badge: badge) {
                    ProviderLogo(provider: p, size: 14, compact: true).panelLogoStyle()
                } trailing: {
                    if let sample, accounts.isStale(p, date: sample.date), !sample.value.limits.isEmpty {
                        let ageText = Accounts.age(Date().timeIntervalSince(sample.date))
                        HStack(spacing: 2) {
                            Image(systemName: "clock.badge.exclamationmark").accessibilityHidden(true)
                            Text(ageText).lineLimit(1)
                        }
                        .font(.caption2).foregroundStyle(.orange)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(L10n.tr("Ancien relevé, \(ageText)", en: "Stale reading, \(ageText)"))
                    }
                }
                .help(help)
            } else {
                HStack(spacing: 7) {
                    ProviderLogo(provider: p, size: 18).panelLogoStyle()
                    Text(p.name).font(.headline).lineLimit(1).help(help)
                    if let badge { PlanBadge(text: badge) }
                    Spacer()
                    if primary {
                        Text(L10n.tr("Principal", en: "Primary")).font(.caption).foregroundStyle(.secondary)
                            .help(L10n.tr("Fournisseur principal", en: "Primary provider"))
                    }
                }
            }
            if case .signedOut = accounts.states[p], p == .claude {
                Text(L10n.tr("Client Claude déconnecté · claude auth login dans un terminal", en: "Claude client signed out · run claude auth login in Terminal"))
                    .foregroundStyle(.red).font(.caption)
            } else if (!panel.compact && !(accounts.isReady(p) && badge != nil)) || sample == nil || !accounts.isReady(p) {
                Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption)
            }
            if let sample {
                ForEach(displayedLimits) { quota in
                    QuotaRow(quota: quota, arbitrage: panel.showArbitrage && !shared, compact: panel.compact, showWarningIcon: panel.tab == .essential,
                             compactTitle: panel.compact ? p.compactTitle(for: quota) : nil)
                    if !shared { ResumeWatchButton(provider: p, quota: quota, compact: panel.compact) }
                    if quota.id == trendQuota?.id {
                        TrendDisclosure(provider: p, journal: accounts.journal, quota: quota, compact: panel.compact)
                    }
                }
                if sample.value.limits.isEmpty { Text(L10n.tr("Ce client ne fournit aucun quota chiffré.", en: "This client provides no quota figures.")).font(.caption) }
                if !panel.compact {
                    let stale = accounts.isStale(p, date: sample.date)
                    let stamp = readingStamp(sample.date)
                    HStack(spacing: 3) {
                        if stale {
                            Image(systemName: "clock.badge.exclamationmark").accessibilityHidden(true)
                        }
                        Text(stamp)
                    }
                    .font(.caption2).foregroundStyle(stale ? Color.orange : Color.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(stale ? L10n.tr("Ancien relevé · \(stamp)", en: "Stale reading · \(stamp)") : stamp)
                }
            }
            if !shared {
                if case .signedOut = accounts.states[p], accounts.canConnect(p) {
                    Button(L10n.tr("Se connecter…", en: "Sign in…")) { open(.providers) }
                }
                if primary {
                    if trendQuota == nil { TrendDisclosure(provider: p, journal: accounts.journal, compact: panel.compact) }
                } else if !panel.compact {
                    HistoryDisclosure(provider: p, budget: budget, open: open)
                }
            }
        }
    }

    private func readingHelp(_ sample: (value: Reading, date: Date), provider: Provider) -> String {
        [sample.value.plan, sample.value.source, readingStamp(sample.date),
         accounts.isReady(provider) ? nil : accounts.status(provider)]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

private func readingStamp(_ date: Date) -> String {
    let stamp = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Values.locale))
    return L10n.tr("Dernier relevé \(stamp)", en: "Last reading \(stamp)")
}

extension Provider {
    var compactName: String {
        name.replacingOccurrences(of: "GitHub Copilot", with: "Copilot")
    }

    func planBadge(in reading: Reading?, fallbackPlan: String? = nil) -> String? {
        let raw = reading?.plan?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fb = fallbackPlan?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = (raw?.isEmpty == false ? raw : nil) ?? (fb?.isEmpty == false ? fb : nil)
        guard let chosen else { return nil }
        if self == .kiro, chosen.hasPrefix("Kiro ") { return String(chosen.dropFirst(5)) }
        return chosen
    }

    func compactBadge(in reading: Reading?, fallbackPlan: String? = nil) -> String? {
        if let reading, let badge = reading.limits.lazy.compactMap({ $0.compactLabel.badge }).first { return badge }
        return planBadge(in: reading, fallbackPlan: fallbackPlan)
    }

    func compactTitle(for quota: Quota) -> String? {
        if self == .kiro && quota.id == "plan" || self == .copilot && quota.id == "premium_interactions" { return L10n.tr("Mois", en: "Month") }
        return nil
    }
}

// Fournisseurs à 0 %, une ligne chacun ; le détail est dans l’info-bulle.
struct UnusedCard: View {
    let providers: [Provider]
    @ObservedObject var accounts: Accounts
    @ObservedObject private var languageStore = LanguageStore.shared
    var compact = false

    var body: some View {
        TimelineView(.everyMinute) { content(now: $0.date) }
    }

    private func content(now: Date) -> some View {
        Card(compact: compact) {
            if compact {
                CardHeader(title: L10n.tr("Inutilisés", en: "Unused")) { PanelSymbol(name: "moon.zzz") } trailing: { EmptyView() }
            } else {
                Label { Text(L10n.tr("Inutilisés", en: "Unused")) } icon: { Image(systemName: "moon.zzz").panelLogoStyle() }.font(.headline)
            }
            ForEach(providers) { p in
                let sample = accounts.readings[p]
                let badge = compact ? p.compactBadge(in: sample?.value) : p.planBadge(in: sample?.value)
                HStack(spacing: 7) {
                    ProviderLogo(provider: p, size: 14, compact: compact).panelLogoStyle()
                    Text(compact ? p.compactName : p.name).lineLimit(1)
                    if let badge { PlanBadge(text: badge) }
                    Spacer(minLength: 6)
                    Text(L10n.percent(0)).fontWeight(.semibold).monospacedDigit().foregroundStyle(usageColor(0))
                        .fixedSize().frame(minWidth: compact ? 36 : 33, alignment: .trailing)
                    let resets = sample?.value.limits.compactMap(\.reset) ?? []
                    let reset = resets.filter { $0 > now }.min() ?? resets.max()
                    Text(reset.map { Forecast.countdown(to: $0, now: now) } ?? "")
                        .font(compact ? .caption : .caption2).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 46, alignment: .trailing)
                }
                .font(.callout)
                .contentShape(Rectangle())
                .help(help(sample))
                .accessibilityElement(children: .combine)
                // Des crédits qui expirent restent visibles, même inutilisés.
                ForEach(sample?.value.limits ?? []) { quota in
                    if let expiry = Forecast.expiry(quota, now: now) {
                        Text(expiry)
                            .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func help(_ sample: (value: Reading, date: Date)?) -> String {
        guard let sample else { return "" }
        return (sample.value.limits.map { quota in
            let renewal = quota.reset.map { date in
                let stamp = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Values.locale))
                return L10n.tr(" · renouvellement \(stamp)", en: " · resets \(stamp)")
            }
            return quota.title + (quota.value.map { " · \($0)" } ?? "") + (renewal ?? "")
        } + [readingStamp(sample.date)]).joined(separator: "\n")
    }
}
