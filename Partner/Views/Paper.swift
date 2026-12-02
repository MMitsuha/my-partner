import SwiftUI

struct Paper {
    let dark: Bool
    var page: Color { dark ? Color(red: 0.13, green: 0.13, blue: 0.12) : Color(red: 0.982, green: 0.974, blue: 0.951) }
    var rail: Color { dark ? Color(white: 0.16) : Color(red: 0.944, green: 0.935, blue: 0.900) }
    var rust: Color { dark ? Color(red: 0.94, green: 0.67, blue: 0.49) : Color(red: 0.56, green: 0.29, blue: 0.17) }
}

struct Signature: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "camera.aperture").foregroundStyle(Paper(dark: scheme == .dark).rust)
            Text(verbatim: "Partner").fontDesign(.serif)
        }
        .font(.system(size: size, weight: .medium))
        .accessibilityElement(children: .combine)
    }
}
