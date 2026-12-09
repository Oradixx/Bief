// Image du panneau, pour la partager. Les vues sont dessinées par AppKit dans une fenêtre hors écran : `ImageRenderer`
// ne rend ni les boutons du système ni le contenu d’une zone de défilement.

import SwiftUI

@MainActor
enum PanelPicture {
    static func image(of view: some View, appearance: NSAppearance) -> NSImage? {
        // Le fond remplit toute la vue : une hauteur arrondie ne laisse pas de rangée transparente.
        let host = NSHostingView(rootView: view.frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 600), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        guard size.width > 0, size.height > 0, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    /// Remplace le contenu du presse-papiers ; faux si rien n’a pu être dessiné, et il est alors laissé tel quel.
    @discardableResult
    static func copy(_ view: some View, appearance: NSAppearance, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let image = image(of: view, appearance: appearance) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([image])
    }
}
