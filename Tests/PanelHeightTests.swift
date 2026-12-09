import Foundation

@main
enum PanelHeightTests {
    static func main() {
        let visibleHeight: CGFloat = 840
        let limit = PanelLayout.contentLimit(visibleHeight: visibleHeight)

        func check(_ actual: CGFloat, _ expected: CGFloat, _ label: String) {
            guard actual == expected else {
                fatalError("\(label) : \(actual) pt au lieu de \(expected) pt")
            }
        }

        check(limit, 796, "flèche, bordure et marge réservées")
        check(PanelLayout.contentLimit(visibleHeight: 840.5), 796, "plafond arrondi vers le bas")
        check(PanelLayout.contentLimit(visibleHeight: 32), 0, "hauteur utile insuffisante")
        check(PanelLayout.scrollHeight(naturalHeight: 73, fixedHeight: 125, limit: limit),
              73, "onglet court à sa hauteur naturelle")
        check(PanelLayout.scrollHeight(naturalHeight: 2_787, fixedHeight: 148, limit: limit),
              648, "contenu long avec ligne Mac et lanceurs")
        check(PanelLayout.scrollHeight(naturalHeight: 2_787, fixedHeight: 120, limit: limit),
              676, "le défilement récupère la hauteur libérée")
        check(PanelLayout.scrollHeight(naturalHeight: 210, fixedHeight: 148, limit: 140),
              0, "le défilement ne reçoit jamais une hauteur négative")
        print("OK · hauteur du panneau")
    }
}
