import SwiftUI

struct QuillEmptyState: View {
    let symbol: String
    let title: String
    let description: String
    var minHeight: CGFloat = 240

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(QuillTheme.detail)
                .frame(width: 56, height: 56)
                .background(QuillTheme.inset.opacity(0.85), in: Circle())
                .overlay {
                    Circle().strokeBorder(QuillTheme.edge, lineWidth: 0.7)
                }
                .accessibilityHidden(true)
            Text(title)
                .font(QuillTheme.heading)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text(description)
                .font(.system(size: 13))
                .foregroundStyle(QuillTheme.detail)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 340)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .center)
    }
}
