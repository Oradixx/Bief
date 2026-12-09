import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class Bief: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let accounts = Accounts()
    private let shares = SharesModel()
    private let plans = PlanStore()
    private lazy var budget = BudgetModel(journal: accounts.journal, plans: plans)
    private var item: NSStatusItem!
    private let panel = NSPopover()
    private var window: NSWindow?
    private var observer: AnyCancellable?
    private var styleObserver: AnyCancellable?
    private var timer: Timer?

    static func main() {
        let app = NSApplication.shared
        // Avant `Bief()`, qui lit les réglages et le journal d’après les fournisseurs et le dossier déclarés.
        AppExtensions.register()
        ProviderRegistry.seal()
        let delegate = Bief()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        budget.detectedPlan = { [weak accounts] key in
            Provider(rawValue: key).flatMap { accounts?.readings[$0]?.value.plan }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        panel.behavior = .transient
        panel.contentViewController = NSHostingController(rootView: QuotasPanel(accounts: accounts, shares: shares, budget: budget, configure: { [weak self] in self?.showConnections() }))
        observer = accounts.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.updateIcon() }
        styleObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: ExtensionSlots.barNeedsUpdate))
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.updateIcon() }
        updateIcon()
        accounts.refreshDue()
        refreshPlans()
        if accounts.enabled.isEmpty && !UserDefaults.standard.bool(forKey: "welcomed") { showConnections() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.accounts.refreshDue(); self?.refreshPlans(); self?.updateIcon() }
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
        if let p = accounts.primary, let quota = accounts.currentQuota {
            let gauge = StatusGauge(provider: p, quota: quota, style: .current)
            if let accessory {
                button.image = barImage(beside(gauge, accessory), for: button)
            } else {
                button.image = barImage(gauge, for: button)
            }
            title = "\(p.name) · \(quota.title) · \((quota.used / 100).formatted(.percent.precision(.fractionLength(0)))) consommés"
        } else {
            if let accessory {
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

    private func beside(_ gauge: some View, _ accessory: BarAccessory) -> some View {
        HStack(spacing: 4) {
            gauge
            accessory.view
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
        guard let button = item.button else { return }
        accounts.refreshDue()
        shares.refresh()
        plans.reload()
        ExtensionSlots.notifyPanelWillOpen()
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func showConnections() {
        panel.performClose(nil)
        accounts.discover()
        if window == nil {
            let content = ConnectionsView(accounts: accounts, finish: { [weak self] in
                UserDefaults.standard.set(true, forKey: "welcomed")
                self?.window?.close()
            })
            let w = NSWindow(contentViewController: NSHostingController(rootView: content))
            w.title = "Fournisseurs · \(AppIdentity.name)"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            let rows = accounts.clients.isEmpty ? Provider.allCases.count : accounts.clients.count
            let height = ExtensionSlots.settingsSections.isEmpty ? min(540, 270 + CGFloat(rows) * 46) : 540
            w.setContentSize(NSSize(width: 540, height: height))
            w.contentMinSize = NSSize(width: 480, height: 320)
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
        showConnections()
        return true
    }
}
