import AppKit
import Carbon
import QuillCore
import SwiftUI

struct ShortcutRecorderButton: View {
    let title: String
    let spec: ShortcutSpec
    let isRecording: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isRecording {
                    Image(systemName: "record.circle.fill")
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    Text("按下快捷键 · Esc 取消")
                        .font(QuillTheme.label)
                } else {
                    Text(spec.displayName)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .foregroundStyle(isRecording || hovered ? QuillTheme.accent : Color.primary)
            .padding(.horizontal, 8)
            .frame(width: 188, height: 32)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                shape.fill(isRecording ? QuillTheme.accent.opacity(0.12) : QuillTheme.inset)
                    .overlay {
                        if isRecording || hovered {
                            shape.strokeBorder(QuillTheme.accent.opacity(isRecording ? 1 : 0.55), lineWidth: 1.5)
                        } else {
                            shape.fill(LinearGradient(
                                colors: [.white.opacity(0.1), .clear, .black.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                        }
                    }
            }
            .contentShape(.rect(cornerRadius: 9))
            .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: isRecording)
        }
        .buttonStyle(PressFeedback())
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(isRecording ? "正在录制，按 Esc 取消" : spec.displayName)
        .help(isRecording ? "取消录制" : "点击录制\(title) · \(spec.displayName)")
    }
}

@MainActor
@Observable
final class ShortcutRecorder {
    enum Target {
        case primary
        case command
    }

    private(set) var target: Target?
    private var monitor: Any?
    private var pendingModifier: Int?
    private var onRecordingChanged: ((Bool) -> Void)?

    func toggle(
        _ next: Target,
        onRecordingChanged: @escaping (Bool) -> Void,
        onRecorded: @escaping (Target, ShortcutSpec) -> Void
    ) {
        if target == next {
            stop()
            return
        }
        target = next
        pendingModifier = nil
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, let target = self.target else { return event }
            if event.type == .keyDown && event.keyCode == kVK_Escape {
                self.stop()
            } else if let spec = self.shortcut(for: event) {
                onRecorded(target, spec)
                self.stop()
            }
            return nil
        }
        guard monitor != nil else {
            target = nil
            return
        }
        self.onRecordingChanged = onRecordingChanged
        onRecordingChanged(true)
    }

    func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        pendingModifier = nil
        target = nil
        onRecordingChanged?(false)
        onRecordingChanged = nil
    }

    private func shortcut(for event: NSEvent) -> ShortcutSpec? {
        let keyCode = Int(event.keyCode)
        let flags = UInt64(event.modifierFlags.rawValue) & ShortcutSpec.relevantModifierMask
        if event.type == .keyDown {
            guard !event.isARepeat else { return nil }
            let keyLabel = Self.keyLabel(for: keyCode, characters: event.charactersIgnoringModifiers)
            let display = ShortcutSpec.formatCombo(keyCode: keyCode, modifiers: flags, keyLabel: keyLabel)
            return ShortcutSpec(kind: .keyCombo, keyCode: keyCode, modifiers: flags, displayName: display)
        }

        guard let label = ShortcutSpec.modifierLabel(for: keyCode) else { return nil }
        let flag = ShortcutSpec.modifierFlag(for: keyCode)
        if flags == 0, pendingModifier == keyCode {
            return ShortcutSpec(kind: .modifierOnly, keyCode: keyCode, modifiers: flag, displayName: label)
        }
        pendingModifier = flags == flag && pendingModifier == nil ? keyCode : nil
        return nil
    }

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space",
        kVK_Return: "Return",
        kVK_Tab: "Tab",
        kVK_Delete: "Delete",
        kVK_LeftArrow: "←",
        kVK_RightArrow: "→",
        kVK_UpArrow: "↑",
        kVK_DownArrow: "↓",
        kVK_F1: "F1",
        kVK_F2: "F2",
        kVK_F3: "F3",
        kVK_F4: "F4",
        kVK_F5: "F5",
        176: "F5",
        kVK_F6: "F6",
        kVK_F7: "F7",
        kVK_F8: "F8",
        kVK_F9: "F9",
        kVK_F10: "F10",
        kVK_F11: "F11",
        kVK_F12: "F12"
    ]

    private static func keyLabel(for keyCode: Int, characters: String?) -> String {
        if let named = specialKeys[keyCode] { return named }
        if let characters, !characters.isEmpty { return characters.uppercased() }
        return "Key\(keyCode)"
    }
}
