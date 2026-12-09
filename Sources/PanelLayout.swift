import SwiftUI

/// Mesure les trois zones du panneau dans la même passe, y compris au premier affichage.
struct PanelLayout: Layout {
    static let width: CGFloat = 360
    static let compactWidth: CGFloat = 320
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 10
    static let compactSpacing: CGFloat = 8
    let heightLimit: CGFloat
    var compact = false

    private var spacing: CGFloat { compact ? Self.compactSpacing : Self.spacing }

    static func contentLimit(visibleHeight: CGFloat) -> CGFloat {
        // La fenêtre AppKit ajoute 26 pt au contenu (flèche comprise). On garde 18 pt de marge.
        max(0, floor(visibleHeight - 44))
    }

    static func scrollHeight(naturalHeight: CGFloat, fixedHeight: CGFloat, limit: CGFloat) -> CGFloat {
        min(naturalHeight, max(0, limit - fixedHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (compact ? Self.compactWidth : Self.width)
        let sizes = heights(in: subviews, width: width, limit: heightLimit)
        return CGSize(width: width, height: sizes.total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = heights(in: subviews, width: bounds.width, limit: min(heightLimit, bounds.height))
        let width = max(0, bounds.width - 2 * Self.padding)
        let x = bounds.minX + Self.padding
        let top = bounds.minY + Self.padding
        let scroll = top + sizes.header + spacing
        subviews[0].place(at: CGPoint(x: x, y: top), anchor: .topLeading,
                          proposal: .init(width: width, height: sizes.header))
        subviews[1].place(at: CGPoint(x: x, y: scroll), anchor: .topLeading,
                          proposal: .init(width: width, height: sizes.scroll))
        subviews[2].place(at: CGPoint(x: x, y: scroll + sizes.scroll + spacing), anchor: .topLeading,
                          proposal: .init(width: width, height: sizes.footer))
    }

    private func heights(in subviews: Subviews, width: CGFloat, limit: CGFloat)
        -> (header: CGFloat, scroll: CGFloat, footer: CGFloat, total: CGFloat) {
        // Sans proposition de hauteur, la ScrollView donne la hauteur naturelle de son contenu.
        let ideal = ProposedViewSize(width: max(0, width - 2 * Self.padding), height: nil)
        let header = subviews[0].sizeThatFits(ideal).height
        let natural = subviews[1].sizeThatFits(ideal).height
        let footer = subviews[2].sizeThatFits(ideal).height
        let fixed = header + footer + 2 * Self.padding + spacing * (footer > 0 ? 2 : 1)
        let scroll = Self.scrollHeight(naturalHeight: natural, fixedHeight: fixed, limit: limit)
        return (header, scroll, footer, min(limit, fixed + scroll))
    }
}
