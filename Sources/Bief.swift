import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class Bief: NSObject, NSApplicationDelegate {
    private let accounts = Accounts()
    private let shares = SharesModel()
    private let plans = PlanStore()
    private lazy var budget = BudgetModel(journal: accounts.journal, plans: plans)
    private let panelModel = PanelModel()
    private let settings = SettingsModel()
    private var item: NSStatusItem!
    private let panel = NSPopover()
    private lazy var panelHost: NSHostingController<QuotasPanel> = {
        let host = NSHostingController(rootView: QuotasPanel(
            accounts: accounts, shares: shares, budget: budget, panel: panelModel,
            open: { [weak self] in self?.showSettings($0) }))
        host.sizingOptions.insert(.preferredContentSize)
        return host
    }()
    private var preparedPanelLimit: CGFloat?
    private var window: NSWindow?
    private var observer: AnyCancellable?
    private var styleObserver: AnyCancellable?
    private var timer: Timer?
    private var fastTimer: Timer?

    static func main() {
        // Avant `Bief()`, qui lit les réglages et le journal d’après les fournisseurs et le dossier déclarés.
        AppExtensions.register()
        if ProcessInfo.processInfo.environment["BIEF_CHECK_EXTENSIONS"] != nil {
            fputs("Le crochet de démarrage n’a pas confirmé son exécution.\n", stderr)
            exit(78)
        }
        let app = NSApplication.shared
        ProviderRegistry.seal()
        let delegate = Bief()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        budget.following = { [weak accounts] in accounts?.enabled.map(\.rawValue) ?? [] }
        budget.detectedPlan = { [weak accounts] key in
            Provider(rawValue: key).flatMap { accounts?.readings[$0]?.value.plan }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        panel.behavior = .transient
        panel.animates = false
        panel.contentViewController = panelHost
        // Préparer la première taille d’ancrage pendant le lancement.
        if let screen = item.button?.window?.screen { preparePanel(for: screen) }
        observer = accounts.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.updateIcon() }
        styleObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: ExtensionSlots.barNeedsUpdate))
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.updateIcon() }
        updateIcon()
        accounts.refreshDue()
        refreshPlans()
        if accounts.enabled.isEmpty && !UserDefaults.standard.bool(forKey: "welcomed") { showSettings(.providers) }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.accounts.refreshDue(); self?.refreshPlans(); self?.updateIcon() }
        }
        // Un complément relu plus vite que chaque minute : seules les relectures échues partent, le reste attend.
        let beat = Accounts.heartbeat()
        if beat < 60 {
            fastTimer = Timer.scheduledTimer(withTimeInterval: beat, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.accounts.refreshDue() }
            }
        }
    }

    // Les prix ne sont relus en ligne que pour les abonnements suivis ou payés.
    private func refreshPlans() {
        let wanted = Set(accounts.enabled.map(\.rawValue)).union(accounts.journal.payments.keys)
        Task { await plans.refreshIfDue(for: wanted) }
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        var title: String
        let accessory = ExtensionSlots.barAccessory?()
        let (gauges, fallback) = accounts.barPresentation
        if !gauges.isEmpty {
            let gauge = BarGauges(gauges: gauges, style: .current)
            if let accessory {
                button.image = barImage(beside(gauge, accessory), for: button)
            } else {
                button.image = barImage(gauge, for: button)
            }
            title = gauges.map {
                "\($0.provider.name) · \($0.quota.title) · \(barPercent($0.quota.used)) % consommés"
            }.joined(separator: "\n")
        } else {
            if let provider = fallback {
                button.image = barImage(beside(BarLogo(provider: provider), accessory), for: button)
            } else if let accessory {
                button.image = barImage(beside(Image(systemName: "gauge.medium"), accessory), for: button)
            } else {
                button.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: nil)
            }
            title = accounts.primary.map { "\($0.name) · \(accounts.status($0))" } ?? "Configurer les fournisseurs"
        }
        if let description = accessory?.description { title += " · \(description)" }
        button.toolTip = "\(AppIdentity.name) · \(title)"
        button.setAccessibilityLabel(AppIdentity.name)
        button.setAccessibilityValue(title)
    }

    private func beside(_ gauge: some View, _ accessory: BarAccessory?) -> some View {
        HStack(spacing: 4) {
            gauge
            if let accessory { accessory.view }
        }
        .frame(height: 22)
        .foregroundStyle(.black)
    }

    private func barImage(_ content: some View, for button: NSStatusBarButton) -> NSImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage
        image?.isTemplate = true
        return image
    }

    @objc private func togglePanel() {
        if panel.isShown { panel.performClose(nil); return }
        guard let button = item.button, let screen = button.window?.screen else { return }
        preparePanel(for: screen)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isShown else { return }
            self.accounts.refreshDue()
            self.shares.refresh()
            self.plans.reload()
            self.panelModel.refresh()
            ExtensionSlots.notifyPanelWillOpen()
        }
    }

    private func preparePanel(for screen: NSScreen) {
        let limit = PanelLayout.contentLimit(visibleHeight: screen.visibleFrame.height)
        if preparedPanelLimit != limit {
            preparedPanelLimit = limit
            panelHost.rootView.contentHeightLimit = limit
        }
        // AppKit choisit l’ancrage dans show(). On utilise le contenu déjà chargé et borné.
        panelHost.view.layoutSubtreeIfNeeded()
        panel.contentSize = panelHost.view.fittingSize
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if let screen = item.button?.window?.screen { preparePanel(for: screen) }
    }

    private func showSettings(_ pane: SettingsPane) {
        panel.performClose(nil)
        accounts.discover()
        plans.reload()
        settings.pane = pane
        if window == nil {
            let content = SettingsView(settings: settings, accounts: accounts, shares: shares, budget: budget,
                                       panel: panelModel, finish: { [weak self] in
                UserDefaults.standard.set(true, forKey: "welcomed")
                self?.window?.close()
            })
            let w = NSWindow(contentViewController: NSHostingController(rootView: content))
            w.title = "Réglages · \(AppIdentity.name)"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.setContentSize(NSSize(width: 760, height: 540))
            w.contentMinSize = NSSize(width: 710, height: 450)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        accounts.returnedFromLogin()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(.providers)
        return true
    }
}
