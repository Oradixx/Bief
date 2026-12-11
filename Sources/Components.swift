// Petits éléments d’interface communs au panneau et aux réglages.

import SwiftUI

struct Card<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var compact = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 8) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(contrast == .increased ? 0.14 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(contrast == .increased ? 0.28 : 0), lineWidth: 1))
    }
}

struct CardHeader<Icon: View, Trailing: View>: View {
    let title: String
    var badge: String? = nil
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 7) {
            icon
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let badge { PlanBadge(text: badge) }
            Spacer(minLength: 6)
            trailing
        }
    }
}

struct PlanBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String

    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(contrast == .increased ? 0.22 : 0.15)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(contrast == .increased ? 0.30 : 0), lineWidth: 1))
    }
}

@MainActor
private final class CapsuleHover<Value: Hashable>: ObservableObject {
    @Published var hovered: Value?
}

/// Sélecteur en capsules, plus compact que le sélecteur segmenté du système.
struct CapsulePicker<Value: Hashable>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var wide = false
    @StateObject private var hover = CapsuleHover<Value>()

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                let hovered = hover.hovered == option.value
                Button { selection = option.value } label: {
                    Text(option.label).font(.caption.weight(.medium)).monospacedDigit()
                        .frame(maxWidth: wide ? .infinity : nil)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Capsule().fill(selected ? Color.secondary.opacity(contrast == .increased ? 0.36 : 0.28)
                                                   : hovered ? Color.secondary.opacity(0.10) : Color.clear))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hover.hovered = inside ? option.value : (hover.hovered == option.value ? nil : hover.hovered)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.secondary.opacity(contrast == .increased ? 0.18 : 0.12)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.28 : 0), lineWidth: 1))
        .fixedSize(horizontal: !wide, vertical: true)
        .accessibilityElement(children: .contain)
    }
}
