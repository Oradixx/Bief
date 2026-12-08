import SwiftUI

struct QuotaArc: Shape {
    let percent: Int
    let weekly: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let fraction = Double(min(100, max(0, percent))) / 100
        guard fraction > 0 else { return path }
        let center = CGPoint(x: rect.midX, y: 12.7)
        let radius = 11.5
        let thickness = 1.5
        if !weekly {
            path.addArc(center: center, radius: radius, startAngle: .degrees(150),
                        endAngle: .degrees(150 + 240 * fraction), clockwise: false)
            return path.strokedPath(StrokeStyle(lineWidth: thickness, lineCap: .round))
        }

        // Les secteurs fermés gardent des bords radiaux nets jusque dans l’image de 22 pt.
        let count = 7
        let gap = 10.0
        let sweep = (240.0 - Double(count - 1) * gap) / Double(count)
        let outer = radius + thickness / 2
        let inner = radius - thickness / 2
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

    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: provider.rawValue, withExtension: "svg", subdirectory: "logos"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: provider == .kiro ? "k.square" : "circle.dashed")
                    .resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusGauge: View {
    let provider: Provider
    let quota: Quota
    var body: some View {
        ZStack {
            QuotaArc(percent: 100, weekly: quota.weekly).opacity(quota.weekly ? 0.40 : 0.26)
            QuotaArc(percent: Int(min(100, max(0, quota.used)).rounded()), weekly: quota.weekly)
            ProviderLogo(provider: provider, size: provider == .claude ? 17 : 20)
                .opacity(0.88)
                .position(x: provider == .claude ? 12.78 : 13, y: provider == .claude ? 12.94 : 12.2)
        }
        .foregroundStyle(.black)
        .frame(width: 26, height: 22)
    }
}
