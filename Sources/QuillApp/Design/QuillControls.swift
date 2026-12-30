import AppKit
import SwiftUI

enum QuillButtonRole {
    case primary
    case secondary
    case destructive
}

struct QuillButtonStyle: ButtonStyle {
    var role: QuillButtonRole = .secondary
    var compact = false
    var horizontalPadding: CGFloat = 16
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let height: CGFloat = compact ? QuillTheme.compactControlHeight : QuillTheme.controlHeight
        let radius: CGFloat = compact ? 11 : 12
        configuration.label
            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(backgroundFill)
            }
            .overlay {
                if role != .primary || !enabled {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(QuillTheme.edge, lineWidth: 0.7)
                }
            }
            .brightness(pressed ? -0.08 : (enabled && hovered ? 0.04 : 0))
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .contentShape(.rect(cornerRadius: radius, style: .continuous))
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: pressed)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: enabled)
            .onHover { hovered = $0 }
    }

    private var foregroundColor: Color {
        guard enabled else { return QuillTheme.detail.opacity(0.62) }
        return switch role {
        case .primary: .white
        case .secondary: .primary
        case .destructive: QuillTheme.danger
        }
    }

    private var backgroundFill: AnyShapeStyle {
        guard enabled else { return AnyShapeStyle(QuillTheme.inset.opacity(0.72)) }
        return switch role {
        case .primary: AnyShapeStyle(QuillTheme.action.gradient)
        case .secondary: AnyShapeStyle(QuillTheme.inset.opacity(0.86))
        case .destructive: AnyShapeStyle(QuillTheme.danger.opacity(0.14))
        }
    }
}

struct QuillToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            let trackColor = configuration.isOn ? QuillTheme.action : QuillTheme.switchOff
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(trackColor.opacity(enabled ? (hovered ? 0.92 : 1) : 0.45))
                    .frame(width: 48, height: 28)
                Circle()
                    .fill(.white)
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.18), radius: 2.5, y: 1)
                    .padding(3)
            }
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.18), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
        .onHover { hovered = $0 }
    }
}

struct QuillSegmentedPicker<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var minHeight: CGFloat = 34
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.value) { option in
                segment(option)
            }
        }
        .padding(4)
        .background(
            QuillTheme.inset.opacity(reduceTransparency ? 1 : 0.78),
            in: Capsule(style: .continuous)
        )
        .overlay {
            Capsule(style: .continuous).strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: selection)
    }

    private func segment(_ option: (value: Value, title: String)) -> some View {
        let selected = selection == option.value
        return Button {
            guard !selected else { return }
            selection = option.value
        } label: {
            Text(option.title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(selected ? QuillTheme.accent : QuillTheme.detail)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .background {
                    if selected {
                        Capsule(style: .continuous)
                            .fill(QuillTheme.surface)
                            .shadow(color: .black.opacity(0.11), radius: 3, y: 1)
                            .matchedGeometryEffect(id: "quillSegment", in: indicator)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct QuillSelectMenu<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var width: CGFloat?
    var controlHeight: CGFloat = QuillTheme.controlHeight
    var fontSize: CGFloat = 13.5
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var isOpen = false
    @State private var anchorView: NSView?

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? String(describing: selection)
    }

    var body: some View {
        Button(action: presentNativeMenu) {
            HStack(spacing: 8) {
                Text(currentTitle)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(enabled ? Color.primary : QuillTheme.detail.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isOpen ? QuillTheme.accent : QuillTheme.detail)
            }
            .padding(.horizontal, controlHeight < 36 ? 11 : 14)
            .frame(maxWidth: width ?? .infinity, minHeight: controlHeight)
            .background(
                QuillTheme.surface.opacity(enabled ? (hovered || isOpen ? 1.0 : 0.9) : 0.55),
                in: .rect(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isOpen ? QuillTheme.accent.opacity(0.72) : QuillTheme.edge,
                        lineWidth: isOpen ? 1.5 : 0.8
                    )
            }
            .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
            .contentShape(.rect(cornerRadius: 12, style: .continuous))
            .background(SelectMenuAnchor { view in
                if anchorView !== view { anchorView = view }
            })
        }
        .buttonStyle(.plain)
        .frame(width: width)
        .accessibilityLabel(title)
        .accessibilityValue(currentTitle)
        .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: hovered)
        .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: isOpen)
        .onHover { hovered = $0 }
    }

    private func presentNativeMenu() {
        guard enabled, let anchor = anchorView, !options.isEmpty else { return }
        let menu = NSMenu(title: title)
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let maxTextWidth = options
            .map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        let menuWidth = min(360, max(anchor.bounds.width, maxTextWidth + 52))
        menu.minimumWidth = menuWidth
        for option in options {
            let value = option.value
            let item = NSMenuItem()
            let row = SelectMenuRowView(
                title: option.title,
                isSelected: option.value == selection,
                width: menuWidth
            ) {
                selection = value
            }
            item.view = row
            menu.addItem(item)
        }
        isOpen = true
        _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
        isOpen = false
    }
}

private struct SelectMenuAnchor: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView) }
    }
}

@MainActor
private final class SelectMenuRowView: NSView {
    private static let rowHeight: CGFloat = 34

    private let title: String
    private let isSelected: Bool
    private let onSelect: () -> Void
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }

    init(title: String, isSelected: Bool, width: CGFloat, onSelect: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.onSelect = onSelect
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.rowHeight))
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var allowsVibrancy: Bool { true }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        enclosingMenuItem?.menu?.cancelTracking()
        onSelect()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 6, dy: 2)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        if isHovered {
            QuillTheme.actionNSColor.setFill()
            pillPath.fill()
        } else if isSelected {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            pillPath.fill()
        }

        let fgColor: NSColor = isHovered ? .white : .labelColor
        let font = NSFont.systemFont(ofSize: 13.5, weight: isSelected ? .semibold : .medium)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fgColor,
            .paragraphStyle: style
        ]
        let textSize = (title as NSString).size(withAttributes: attrs)
        let trailingReserve: CGFloat = isSelected ? 34 : 16
        let textRect = NSRect(
            x: 16,
            y: round((bounds.height - textSize.height) * 0.5),
            width: max(20, bounds.width - 16 - trailingReserve),
            height: ceil(textSize.height)
        )
        (title as NSString).draw(in: textRect, withAttributes: attrs)

        if isSelected,
           let symbol = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                .applying(.init(paletteColors: [isHovered ? .white : QuillTheme.accentNSColor]))
            if let tinted = symbol.withSymbolConfiguration(cfg) {
                let iconSize = tinted.size
                let iconRect = NSRect(
                    x: bounds.maxX - 16 - iconSize.width,
                    y: round((bounds.height - iconSize.height) * 0.5),
                    width: iconSize.width,
                    height: iconSize.height
                )
                tinted.draw(in: iconRect)
            }
        }
    }
}

struct QuillStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let onChange: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            stepButton("减少 \(step)", symbol: "minus", delta: -step)
            Text("\(value)")
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(minWidth: 46)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: value)
            stepButton("增加 \(step)", symbol: "plus", delta: step)
        }
        .padding(4)
        .background(QuillTheme.inset.opacity(0.75), in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous).strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
    }

    private func stepButton(_ label: String, symbol: String, delta: Int) -> some View {
        let next = min(range.upperBound, max(range.lowerBound, value + delta))
        let enabled = next != value
        return Button {
            onChange(next)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : QuillTheme.detail.opacity(0.45))
                .frame(width: 32, height: 32)
                .background(QuillTheme.surface.opacity(enabled ? 0.92 : 0.4), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct QuillFieldModifier: ViewModifier {
    var height: CGFloat = QuillTheme.controlHeight
    var isFocused = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13.5))
            .padding(.horizontal, 14)
            .frame(height: height)
            .background(
                QuillTheme.surface.opacity(enabled ? 0.9 : 0.55),
                in: .rect(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ? QuillTheme.accent.opacity(0.72) : QuillTheme.edge,
                        lineWidth: isFocused ? 1.5 : 0.8
                    )
            }
            .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
    }
}

extension View {
    func quillField(height: CGFloat = QuillTheme.controlHeight, focused: Bool = false) -> some View {
        modifier(QuillFieldModifier(height: height, isFocused: focused))
    }
}
