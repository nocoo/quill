import AppKit
import Carbon
import QuillCore
import SwiftUI

struct ShortcutRecorderButton: View {
    let spec: ShortcutSpec
    let onRecorded: (ShortcutSpec) -> Void
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var pendingModifierKeyCode: Int?
    @State private var sawOtherKey = false

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            HStack(spacing: 6) {
                if isRecording {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                    Text("请按下快捷键 (Esc 取消)")
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Text(spec.displayName)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(minWidth: 164)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isRecording ? Color.accentColor : Color.secondary.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        pendingModifierKeyCode = nil
        sawOtherKey = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handle(event: event)
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        isRecording = false
        pendingModifierKeyCode = nil
        sawOtherKey = false
    }

    private func handle(event: NSEvent) -> NSEvent? {
        let keyCode = Int(event.keyCode)
        if event.type == .keyDown {
            if keyCode == kVK_Escape {
                stopRecording()
                return nil
            }
            sawOtherKey = true
            let rawMods = UInt64(event.modifierFlags.rawValue) & ShortcutSpec.relevantModifierMask
            let keyLabel = Self.label(for: keyCode, characters: event.charactersIgnoringModifiers)
            let display = ShortcutSpec.formatCombo(keyCode: keyCode, modifiers: rawMods, keyLabel: keyLabel)
            let recorded = ShortcutSpec(kind: .keyCombo, keyCode: keyCode, modifiers: rawMods, displayName: display)
            stopRecording()
            onRecorded(recorded)
            return nil
        }

        if event.type == .flagsChanged {
            guard let label = ShortcutSpec.modifierLabel(for: keyCode) else { return nil }
            let flag = ShortcutSpec.modifierFlag(for: keyCode)
            let active = (UInt64(event.modifierFlags.rawValue) & flag) != 0
            if active {
                if pendingModifierKeyCode == nil {
                    pendingModifierKeyCode = keyCode
                    sawOtherKey = false
                } else if pendingModifierKeyCode != keyCode {
                    sawOtherKey = true
                }
            } else if pendingModifierKeyCode == keyCode && !sawOtherKey {
                let recorded = ShortcutSpec(kind: .modifierOnly, keyCode: keyCode, modifiers: flag, displayName: label)
                stopRecording()
                onRecorded(recorded)
            } else if pendingModifierKeyCode == keyCode {
                pendingModifierKeyCode = nil
                sawOtherKey = false
            }
            return nil
        }
        return event
    }

    private static let namedKeyLabels: [Int: String] = [
        kVK_Space: "Space",
        kVK_Return: "Return",
        kVK_Tab: "Tab",
        kVK_Delete: "Delete",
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

    private static func label(for keyCode: Int, characters: String?) -> String {
        if let named = namedKeyLabels[keyCode] {
            return named
        }
        if let characters, !characters.isEmpty {
            return characters.uppercased()
        }
        return "Key\(keyCode)"
    }
}
