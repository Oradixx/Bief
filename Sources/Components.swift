// Petits éléments d’interface communs au panneau et aux réglages.

import SwiftUI

struct Card<Content: View>: View {
    var compact = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 8) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.09)))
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
    let text: String

    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
    }
}

/// Sélecteur en capsules, plus compact que le sélecteur segmenté du système.
struct CapsulePicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var wide = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Text(option.label).font(.caption.weight(.medium)).monospacedDigit()
                        .frame(maxWidth: wide ? .infinity : nil)
                        .padding(.horizontal, 7).padding(.vertical, wide ? 4 : 2)
                        .background(Capsule().fill(selection == option.value ? Color.secondary.opacity(0.28) : Color.clear))
                        .foregroundStyle(selection == option.value ? Color.primary : Color.secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .fixedSize(horizontal: !wide, vertical: true)
    }
}
