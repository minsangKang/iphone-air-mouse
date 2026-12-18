import SwiftUI

struct MethodBadge: View {
    let method: BrightnessMethod

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var label: String {
        switch method {
        case .ddc: return "DDC"
        case .software: return "소프트웨어"
        case .unavailable: return "조절 불가"
        }
    }

    private var color: Color {
        switch method {
        case .ddc: return .green
        case .software: return .orange
        case .unavailable: return .gray
        }
    }
}
