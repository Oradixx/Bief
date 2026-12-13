import Foundation

// Logique pure de détection des reprises : aucune notification réelle, aucun réglage.
@main @MainActor
enum ResumeAlertsTests {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ label: String) {
        if !condition {
            fputs("ÉCHEC : \(label)\n", stderr)
            failures += 1
        }
    }

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    nonisolated static let on: Set<String> = ["claude"]

    static func obs(_ used: Double?, reset: Date?, key: String = "claude/five", provider: String = "claude") -> ResumeDetector.Observation {
        .init(key: key, provider: provider, title: "5 h", used: used, reset: reset)
    }

    static func run(_ states: [String: ResumeWindow], _ o: [ResumeDetector.Observation], now: Date,
                    enabled: Set<String> = on) -> (states: [String: ResumeWindow], fires: [ResumeDetector.Fire]) {
        ResumeDetector.run(states: states, observations: o, enabled: enabled, now: now)
    }

    static func main() {
        let reset = at(3600)

        // 1. Sous le seuil : rien n'est armé, rien n'est notifié.
        var r = run([:], [obs(50, reset: reset)], now: at(0))
        expect(r.fires.isEmpty && r.states.isEmpty, "sous le seuil : rien")

        // 2. Au seuil : armé, sans notification.
        r = run([:], [obs(90, reset: reset)], now: at(0))
        expect(r.fires.isEmpty && r.states["claude/five"]?.saturated == true, "au seuil : armé")
        expect(r.states["claude/five"]?.reset == reset, "au seuil : date mémorisée")
        let armed = r.states

        // 3. Reprise par date dépassée, sans nouveau relevé (minuteur).
        r = run(armed, [], now: at(3601))
        expect(r.fires.count == 1 && r.fires[0].key == "claude/five", "date dépassée sans relevé : une notification")
        expect(r.states["claude/five"]?.saturated == false, "après notification : désarmé")
        let done = r.states

        // 4. Pas de doublon : relevé périmé (≥ 90 %, date passée), puis relevés suivants.
        r = run(done, [obs(97, reset: reset)], now: at(3700))
        expect(r.fires.isEmpty && r.states["claude/five"]?.saturated == false, "relevé périmé : pas de réarmement")
        r = run(r.states, [obs(97, reset: reset)], now: at(7200))
        expect(r.fires.isEmpty, "toujours pas de doublon")
        // Un relevé à 3 % ensuite ne notifie pas non plus (déjà annoncé).
        r = run(r.states, [obs(3, reset: at(3600 + 18000))], now: at(7300))
        expect(r.fires.isEmpty, "relevé bas après annonce : rien")

        // 5. Reprise par chute du taux avec nouvelle date.
        r = run(armed, [obs(2, reset: at(3600 + 18000))], now: at(3650))
        expect(r.fires.count == 1, "taux retombé et date repoussée : notification")

        // 6. Décroissance dans la même fenêtre : ce n'est pas une reprise.
        r = run(armed, [obs(80, reset: reset)], now: at(1800))
        expect(r.fires.isEmpty && r.states["claude/five"]?.saturated == true, "décroissance même fenêtre : on attend")
        // … puis la date arrive.
        r = run(r.states, [obs(80, reset: reset)], now: at(3605))
        expect(r.fires.count == 1, "décroissance puis date dépassée : notification")

        // 7. Fenêtre sans date : la chute du taux suffit.
        r = run([:], [obs(95, reset: nil)], now: at(0))
        expect(r.states["claude/five"]?.saturated == true && ResumeDetector.nextReset(in: r.states) == nil, "sans date : armé, pas de minuteur")
        r = run(r.states, [obs(10, reset: nil)], now: at(100))
        expect(r.fires.count == 1, "sans date : chute du taux")

        // 8. Nouvelle fenêtre déjà saturée : pas de notification, on suit la nouvelle date.
        r = run(armed, [obs(95, reset: at(3600 + 18000))], now: at(3650))
        expect(r.fires.isEmpty && r.states["claude/five"]?.reset == at(3600 + 18000), "nouvelle fenêtre saturée : date suivie")

        // 9. Case décochée : rien ne s'arme, et un état en attente est effacé.
        r = run([:], [obs(99, reset: reset)], now: at(0), enabled: [])
        expect(r.fires.isEmpty && r.states.isEmpty, "case décochée : rien")
        r = run(armed, [], now: at(3601), enabled: [])
        expect(r.fires.isEmpty, "case décochée : pas de notification à la date")

        // 10. Rappel unique : prévient sans la case, puis se consomme.
        var once = ResumeWindow(provider: "claude", title: "5 h")
        once.oneShot = true
        once.saturated = true
        once.reset = reset
        r = run(["claude/five": once], [obs(100, reset: reset)], now: at(100), enabled: [])
        expect(r.fires.isEmpty && r.states["claude/five"]?.oneShot == true, "rappel unique : en attente")
        r = run(r.states, [obs(1, reset: at(3600 + 18000))], now: at(3700), enabled: [])
        expect(r.fires.count == 1 && r.states["claude/five"]?.oneShot == false, "rappel unique : notifie")
        r = run(r.states, [obs(100, reset: at(3600 + 18000))], now: at(3800), enabled: [])
        expect(r.states["claude/five"]?.saturated != true, "rappel unique consommé : pas de réarmement sans case")

        // 11. Compteur sans pourcentage : ignoré.
        r = run([:], [obs(nil, reset: reset)], now: at(0))
        expect(r.fires.isEmpty && r.states.isEmpty, "compteur sans plafond : ignoré")

        // 12. Plusieurs fenêtres indépendantes : une seule notification pour celle qui reprend.
        let week = ResumeDetector.Observation(key: "claude/week", provider: "claude", title: "sem.", used: 95, reset: at(86400))
        r = run([:], [obs(95, reset: reset), week], now: at(0))
        expect(r.states.count == 2, "deux fenêtres armées")
        r = run(r.states, [obs(5, reset: at(3600 + 18000)), week], now: at(3700))
        expect(r.fires.map(\.key) == ["claude/five"], "seule la fenêtre réinitialisée notifie")
        expect(ResumeDetector.nextReset(in: r.states) == at(86400), "prochain minuteur : la fenêtre hebdo")

        // 13. L'état survit à une relance (JSON) et ne se répète pas.
        let data = try! JSONEncoder().encode(armed)
        let restored = try! JSONDecoder().decode([String: ResumeWindow].self, from: data)
        expect(restored == armed, "état : aller-retour JSON")
        r = run(restored, [], now: at(3601))
        expect(r.fires.count == 1, "relance après la date : notification")
        let data2 = try! JSONEncoder().encode(r.states)
        r = run(try! JSONDecoder().decode([String: ResumeWindow].self, from: data2), [], now: at(3700))
        expect(r.fires.isEmpty, "seconde relance : pas de doublon")

        // 14. Libellés FR et EN.
        L10n.override = .fr
        expect(ResumeDetector.message(provider: "Claude", window: "5 h") == "Quota Claude réinitialisé (5 h) : tu peux reprendre", "message FR")
        L10n.override = .en
        expect(ResumeDetector.message(provider: "Claude", window: "") == "Claude quota reset: you can resume", "message EN")
        L10n.override = nil

        if failures > 0 { fputs("\(failures) échec(s)\n", stderr); exit(1) }
        print("OK · reprises (\(14) groupes)")
    }
}
