import Foundation
import SwiftUI

@main @MainActor
enum LocalizationTests {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ label: String) {
        if !condition {
            fputs("ÉCHEC : \(label)\n", stderr)
            failures += 1
        }
    }

    static func main() throws {
        defer { L10n.override = nil }

        // 1. Résolution de la langue
        expect(AppLanguage.system.resolved(preferredLanguages: ["fr-FR"]) == .fr, "système fr-FR -> fr")
        expect(AppLanguage.system.resolved(preferredLanguages: ["fr_CA", "en-US"]) == .fr, "système fr_CA -> fr")
        expect(AppLanguage.system.resolved(preferredLanguages: ["en-US", "fr-FR"]) == .en, "système en-US -> en")
        expect(AppLanguage.system.resolved(preferredLanguages: ["de-DE"]) == .en, "système autre -> en")
        expect(AppLanguage.system.resolved(preferredLanguages: []) == .en, "système vide -> en")
        expect(AppLanguage.fr.resolved(preferredLanguages: ["en-US"]) == .fr, "forçage fr")
        expect(AppLanguage.en.resolved(preferredLanguages: ["fr-FR"]) == .en, "forçage en")

        // 2. Helpers FR vs EN
        L10n.override = .fr
        expect(L10n.tr("Bonjour", en: "Hello") == "Bonjour", "tr FR")
        expect(L10n.percent(42) == "42 %", "percent FR")
        expect(L10n.lessThanOnePercent() == "< 1 %", "lessThanOnePercent FR")
        expect(L10n.list(["A", "B"]) == "A et B", "list 2 FR")
        expect(L10n.list(["A", "B", "C"]) == "A, B et C", "list 3 FR")
        expect(Values.tokens(18_200_000) == "18,2 M" && Values.tokens(417_000) == "417 k", "tokens FR")
        expect(MacStatus.gigabytes(4_187_593_114) == "3,9 Go", "MacStatus FR")
        expect(ShareFormat.percent(1, of: 1000) == "< 1 %", "ShareFormat.percent FR")
        expect(ShareFormat.dollars(0) == "0 $" && ShareFormat.dollars(3.5) == "3,50 $", "ShareFormat.dollars FR")
        expect(Budget.number(12.5) == "12,5", "Budget.number FR")

        L10n.override = .en
        expect(L10n.tr("Bonjour", en: "Hello") == "Hello", "tr EN")
        expect(L10n.percent(42) == "42%", "percent EN")
        expect(L10n.lessThanOnePercent() == "< 1%", "lessThanOnePercent EN")
        expect(L10n.list(["A", "B"]) == "A and B", "list 2 EN")
        expect(L10n.list(["A", "B", "C"]) == "A, B, and C", "list 3 EN")
        expect(Values.tokens(18_200_000) == "18.2 M" && Values.tokens(417_000) == "417 k", "tokens EN")
        expect(MacStatus.gigabytes(4_187_593_114) == "3.9 GB", "MacStatus EN")
        expect(MacStatus.thermalWarning(.serious) != nil && MacStatus.thermalWarning(.serious)?.text != "Mac ralenti (chaleur)",
               "MacStatus thermal EN")
        expect(ShareFormat.percent(1, of: 1000) == "< 1%" && ShareFormat.percent(0, of: 0) == "0%", "ShareFormat.percent EN")
        expect(ShareFormat.dollars(0) == "$0" && ShareFormat.dollars(3.5) == "$3.50", "ShareFormat.dollars EN")
        expect(Budget.number(12.5) == "12.5", "Budget.number EN")

        // 3. Forecast et compactLabel en EN
        let now = Date(timeIntervalSince1970: 1_773_400_000)
        expect(Forecast.countdown(to: now.addingTimeInterval(-60), now: now) == "resets", "countdown resets EN")
        expect(Forecast.countdown(to: now.addingTimeInterval(2 * 86400 + 5 * 3600), now: now) == "2 d 5 h", "countdown 2 d 5 h EN")
        let kiroPlan = Quota(id: "plan", title: "Plan Kiro Pro · month", used: 40, reset: nil, weekly: false)
        expect(kiroPlan.compactLabel.title == "Month" && kiroPlan.compactLabel.badge == "Pro", "compactLabel Plan EN")
        let sevenDays = Quota(id: "m", title: "model-a · 7 days", used: 20, reset: nil, weekly: false)
        expect(sevenDays.compactLabel.title == "model-a" && sevenDays.compactLabel.badge == "7 days", "compactLabel 7 days EN")

        // 4. Providers en EN : quotaPeriod et stabilité des Quota.id Antigravity
        expect(quotaPeriod(in: "5 hours") == "5 h", "quotaPeriod 5 hours EN")
        expect(quotaPeriod(in: "Week") == "wk", "quotaPeriod Week EN")
        expect(quotaPeriod(in: "Other · 30 days") == "30 d", "quotaPeriod 30 days EN")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bief-l10n-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let script = tmp.appendingPathComponent("agy")
        try """
        #!/bin/sh
        case "$1" in
        --version) echo 1.5.25 ;;
        usage) printf 'Gemini Models\\tWeekly Remaining\\t80 %%\\t2030-01-07T00:00:00Z\\nGemini Models\\tFive Hour Remaining\\t90 %%\\nClaude and GPT models\\tWeekly Remaining\\t70 %%\\nClaude and GPT models\\tFive Hour Remaining\\t55%%\\n' ;;
        *) exit 9 ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        if case .available(let reading) = Provider.antigravity.probe(at: script, timeout: 10) {
            expect(reading.limits.map(\.id) == ["gemini.5-heures", "gemini.semaine", "claude-et-gpt.5-heures", "claude-et-gpt.semaine"],
                   "Antigravity Quota.id canoniques préservés en EN")
            expect(reading.limits.map(\.title).allSatisfy { !$0.contains("heures") && !$0.contains("semaine") },
                   "Antigravity titles traduits en EN")
        } else {
            expect(false, "Antigravity probe EN")
        }

        // 5. Catalogue tarifs.json FR vs EN et repli
        let catalog = PlanCatalog.load(from: URL(fileURLWithPath: "Resources/tarifs.json"), now: Date(timeIntervalSince1970: 1_800_000_000))
        if let claudePro = catalog["claude"]?.offers.first(where: { $0.id == "pro" }) {
            L10n.override = .fr
            let frBenefit = claudePro.localizedBenefit
            L10n.override = .en
            let enBenefit = claudePro.localizedBenefit
            expect(frBenefit != enBenefit && !enBenefit.isEmpty, "tarifs.json avantageEn utilisé en EN")
        } else {
            expect(false, "tarifs.json claude/pro introuvable")
        }
        let fallbackOffer = PlanOffer(id: "x", name: "X", price: 10, currency: "USD", perks: "Texte FR uniquement")
        L10n.override = .en
        expect(fallbackOffer.localizedBenefit == "Texte FR uniquement", "repli FR si avantageEn absent")

        // 6. Compatibilité ExtensionSlots.usesBuiltinLocalModels
        ExtensionSlots.handlesLocalModels = false
        ExtensionSlots.settingsSections = []
        expect(ExtensionSlots.usesBuiltinLocalModels, "builtin local models actif par défaut")
        ExtensionSlots.settingsSections = [SettingsSection(title: "Modèles locaux") { AnyView(EmptyView()) }]
        expect(!ExtensionSlots.usesBuiltinLocalModels, "masqué si extension 'Modèles locaux'")
        ExtensionSlots.settingsSections = [SettingsSection(title: "Local Models") { AnyView(EmptyView()) }]
        expect(!ExtensionSlots.usesBuiltinLocalModels, "masqué si extension 'Local Models'")
        ExtensionSlots.settingsSections = []
        ExtensionSlots.handlesLocalModels = true
        expect(!ExtensionSlots.usesBuiltinLocalModels, "masqué si handlesLocalModels")
        ExtensionSlots.handlesLocalModels = false

        if failures > 0 { exit(1) }
        print("Localization : tous les tests passent")
    }
}
