import SwiftUI

private let gaugeStrokeWidth: CGFloat = 1.5

struct QuotaArc: Shape {
    let percent: Int
    let weekly: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let fraction = Double(min(100, max(0, percent))) / 100
        guard fraction > 0 else { return path }
        let center = CGPoint(x: rect.midX, y: 12.7)
        let radius = 11.5
        if !weekly {
            path.addArc(center: center, radius: radius, startAngle: .degrees(150),
                        endAngle: .degrees(150 + 240 * fraction), clockwise: false)
            return path.strokedPath(StrokeStyle(lineWidth: gaugeStrokeWidth, lineCap: .round))
        }

        // Les secteurs fermés gardent des bords radiaux nets jusque dans l’image de 22 pt.
        let count = 7
        let gap = 10.0
        let sweep = (240.0 - Double(count - 1) * gap) / Double(count)
        let outer = radius + gaugeStrokeWidth / 2
        let inner = radius - gaugeStrokeWidth / 2
        for i in 0..<count {
            let fill = min(1, fraction * Double(count) - Double(i))
            guard fill > 0 else { break }
            let start = Angle.degrees(150 + Double(i) * (sweep + gap))
            let end = Angle.degrees(start.degrees + sweep * fill)
            path.move(to: CGPoint(x: center.x + outer * cos(start.radians),
                                  y: center.y + outer * sin(start.radians)))
            path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
        }
        return path
    }
}

struct ProviderLogo: View {
    let provider: Provider
    let size: CGFloat
    var compact = false

    var body: some View {
        Group {
            if let image = provider.logo {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if compact {
                Image(systemName: provider.symbol).font(.system(size: size * 0.9))
            } else {
                Image(systemName: provider.symbol)
                    .resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// Logo recadré sur son encre : chaque logo remplit la même boîte et se centre dans la jauge, quelles que soient les marges
// de son fichier SVG (Claude en a beaucoup, d’autres aucune).
@MainActor private var inkCache: [Provider: NSImage] = [:]

@MainActor func inkLogo(_ provider: Provider) -> NSImage? {
    if let image = inkCache[provider] { return image }
    let source = provider.logo
        ?? NSImage(systemSymbolName: provider.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .medium))
    guard let src = source, src.size.width > 0, src.size.height > 0 else { return nil }
    let k = 256 / max(src.size.width, src.size.height)
    let w = Int(src.size.width * k), h = Int(src.size.height * k)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    src.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    var minX = w, minY = h, maxX = -1, maxY = -1
    if let data = rep.bitmapData {
        let bytesPerRow = rep.bytesPerRow
        let bytesPerPixel = rep.bitsPerPixel / 8
        if bytesPerPixel >= 4 {
            let alphaOffset = rep.bitmapFormat.contains(.alphaFirst) ? 0 : 3
            for y in 0..<h {
                let row = y * bytesPerRow
                for x in 0..<w where data[row + x * bytesPerPixel + alphaOffset] > 12 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
    }
    guard maxX >= minX, let cg = rep.cgImage?.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    else { return nil }
    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    image.isTemplate = true
    inkCache[provider] = image
    return image
}

// Les logos pleins un peu plus petits, les plus fins un peu plus grands : même poids visuel que l’étoile de Claude.
let gaugeLogoScale: [Provider: CGFloat] = [.copilot: 1.06, .mistral: 1.08, .kiro: 0.86]

struct GaugeLogo: View {
    let provider: Provider
    var size: CGFloat = 14  // pair en pixels à 1× et 2× pour rester centré dans le cadre de 26 pt
    var body: some View {
        let s = size * (gaugeLogoScale[provider] ?? provider.addedGaugeScale ?? 1)
        Group {
            if let image = inkLogo(provider) {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                ProviderLogo(provider: provider, size: s)
            }
        }
        .frame(width: s, height: s)
        .accessibilityHidden(true)
    }
}

// Style de la jauge dans la barre des menus (menu ⋯ du panneau, clé « barStyle ») : arc ouvert, anneau complet suivi de
// la période, ou logo suivi du pourcentage et de la période.
enum BarStyle: String, CaseIterable, Identifiable {
    case arc, ring, percent
    var id: String { rawValue }
    var name: String {
        switch self {
        case .arc: return "Arc"
        case .ring: return L10n.tr("Anneau", en: "Ring")
        case .percent: return L10n.tr("Pourcentage", en: "Percentage")
        }
    }
    static var current: BarStyle { BarStyle(rawValue: UserDefaults.standard.string(forKey: "barStyle") ?? "") ?? .arc }
}

/// Pourcentage écrit ou tracé dans la barre : jamais 100 tant que la limite n’est pas atteinte (99,6 % : 99).
func barPercent(_ used: Double?) -> Int {
    let used = min(100, max(0, used ?? 0))
    return used >= 100 ? 100 : min(99, Int(used.rounded()))
}

/// Logo seul, dans la barre, d’un fournisseur sans pourcentage à montrer.
struct BarLogo: View {
    let provider: Provider
    var body: some View {
        GaugeLogo(provider: provider, size: 15)
            .frame(width: 22, height: 22)
            .foregroundStyle(.black)
    }
}

struct BarLabel<Content: View>: View {
    let accessory: BarAccessory?
    var spacing: CGFloat = 4
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: spacing) {
            if let accessory, accessory.leading { accessory.view }
            content
            if let accessory, !accessory.leading { accessory.view }
        }
        .frame(height: 22)
        .foregroundStyle(.black)
    }
}

/// Jauges côte à côte, resserrées quand elles sont trois.
struct BarGauges: View {
    let gauges: [BarGauge]
    var style: BarStyle = .arc
    var body: some View {
        HStack(spacing: gauges.count >= BarMetrics.maximum ? 3 : 7) {
            ForEach(gauges) {
                StatusGauge(provider: $0.provider, quota: $0.quota, style: style)
                    .opacity($0.oldAge == nil ? 1 : 0.55)
            }
        }
        .frame(height: 22)
    }
}

struct StatusGauge: View {
    let provider: Provider
    let quota: Quota
    var style: BarStyle = .arc
    var body: some View {
        let percent = barPercent(quota.used)
        let period = quota.period ?? (quota.weekly ? L10n.tr("sem.", en: "wk") : "")
        Group {
            switch style {
            case .arc:
                HStack(spacing: 1.5) {
                    ZStack {
                        QuotaArc(percent: 100, weekly: quota.weekly).opacity(quota.weekly ? 0.40 : 0.26)
                        QuotaArc(percent: percent, weekly: quota.weekly)
                        // Encre centrée sur le centre de l’arc (13 ; 12,7).
                        GaugeLogo(provider: provider).opacity(0.88).position(x: 13, y: 12.7)
                    }
                    .frame(width: 26, height: 22)
                    if !["", "5 h", "sem.", "wk"].contains(period) {
                        Text(period).font(.system(size: 10.5, weight: .medium)).lineLimit(1).fixedSize().offset(y: 2.5)
                    }
                }
            case .ring:
                HStack(spacing: 3) {
                    ZStack {
                        Circle().strokeBorder(lineWidth: gaugeStrokeWidth).opacity(0.25)
                        if percent > 0 {
                            // Un espace d’au moins 2 pt distingue un quota presque épuisé d’un cercle plein.
                            let end = percent >= 100 ? 1 : min(CGFloat(percent) / 100, 0.96875)
                            Circle().inset(by: gaugeStrokeWidth / 2).trim(from: 0, to: end).stroke(lineWidth: gaugeStrokeWidth).rotationEffect(.degrees(-90))
                        }
                        GaugeLogo(provider: provider, size: 11.5)
                    }
                    .frame(width: 22, height: 22)
                    if !period.isEmpty { Text(period).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize() }
                }
                .frame(height: 22)
            case .percent:
                HStack(spacing: 3) {
                    GaugeLogo(provider: provider, size: 13)
                    VStack(alignment: .leading, spacing: -3) {
                        Text(L10n.percent(percent)).font(.system(size: 11, weight: .bold).monospacedDigit())
                        if !period.isEmpty { Text(period).font(.system(size: 9, weight: .medium)) }
                    }.lineLimit(1).fixedSize()
                }
                .frame(height: 22)
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, style == .arc ? 0 : 1)
    }
}
