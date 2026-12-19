import AppKit
import ApplicationServices
import Carbon
import Foundation
import QuillCore

extension AXPasteboardAdapter {
    func readSelectedText() -> String? {
        guard !IsSecureEventInputEnabled(),
              AXIsProcessTrusted(),
              let element = Self.currentFocusedAXElement(),
              Self.stringAttribute(element, kAXSubroleAttribute as CFString) != "AXSecureTextField" else {
            return nil
        }
        return Self.extractSelectedText(from: element)
    }

    func probeCommandSelection(generation: UInt64, isExplicitCommand: Bool = true) -> CommandSelectionProbe {
        let baseSnap = liveSnapshot()
        let snap = baseSnap.withGeneration(generation)
        if snap.securityBlocked {
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand,
                rejectionMessage: "安全输入已锁定 · 无法读取选区"
            )
        }
        guard snap.accessibilityTrusted,
              let element = Self.currentFocusedAXElement() else {
            return CommandSelectionProbe(
                snapshot: .unsupportedByAX,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand
            )
        }
        let selected = Self.extractSelectedText(from: element) ?? ""
        guard !selected.isEmpty else {
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand
            )
        }
        if CommandSelectionLimits.exceedsLimit(selected) {
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand,
                rejectionMessage: "选区超过 8000 字上限 · 请分段选择"
            )
        }
        if let verified = Self.buildVerifiedEditableProbe(
            element: element,
            selected: selected,
            snap: snap,
            isExplicitCommand: isExplicitCommand
        ) {
            return verified
        }
        let editable = Self.isEditableCommandTarget(element: element)
        return CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: selected),
            capturedSnapshot: snap,
            isEditablePasteCandidate: editable && snap.windowToken != nil && snap.elementToken != nil,
            isExplicitCommand: isExplicitCommand
        )
    }

    private static func extractSelectedText(from element: AXUIElement) -> String? {
        if let direct = stringAttribute(element, kAXSelectedTextAttribute as CFString), !direct.isEmpty {
            return direct
        }
        guard let fullValue = stringAttribute(element, kAXValueAttribute as CFString) else { return nil }
        var rangeRef: CFTypeRef?
        var cfRange = CFRange(location: kCFNotFound, length: 0)
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let axVal = rangeRef.flatMap({ CFGetTypeID($0) == AXValueGetTypeID() ? $0 : nil }),
              AXValueGetValue(unsafeDowncast(axVal, to: AXValue.self), .cfRange, &cfRange) else {
            return nil
        }
        let units = Array(fullValue.utf16)
        guard let checked = UTF16RangeValidator.validate(
            location: cfRange.location,
            length: cfRange.length,
            units: units,
            requireNonEmpty: true
        ) else {
            return nil
        }
        return String(utf16CodeUnits: Array(units[checked.swiftRange]), count: checked.length)
    }

    static func readObservation(element: AXUIElement) -> AXObservationState {
        let value = stringAttribute(element, kAXValueAttribute as CFString)
        var rangeRef: CFTypeRef?
        let rangeErr = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef)
        var cfRange = CFRange(location: kCFNotFound, length: 0)
        let hasRange = rangeErr == .success
            && rangeRef.flatMap { CFGetTypeID($0) == AXValueGetTypeID() ? $0 : nil }
            .map { AXValueGetValue(unsafeDowncast($0, to: AXValue.self), .cfRange, &cfRange) } == true

        if let value, hasRange {
            let units = Array(value.utf16)
            guard let checked = UTF16RangeValidator.validate(
                location: cfRange.location,
                length: cfRange.length,
                units: units,
                requireNonEmpty: false
            ) else {
                // Electron and web inputs frequently expose bogus sentinel ranges; treat as opaque for Cmd+V dictation.
                return .opaqueUnsupported
            }
            // Dictation always prefers Channel B Cmd+V on macOS so Electron/Chromium AXTextArea inputs
            // (which ignore AXSetValue or skip React state updates) receive text reliably with Undo support.
            return .observedText(fullUnits: units, checkedRange: checked, supportsDirectAXWrite: false)
        }
        if hasRange {
            guard let checked = UTF16RangeValidator.validateRangeOnly(
                location: cfRange.location,
                length: cfRange.length
            ) else {
                return .opaqueUnsupported
            }
            return .observedRangeOnly(checkedRange: checked)
        }
        return .opaqueUnsupported
    }

    static func buildVerifiedEditableProbe(
        element: AXUIElement,
        selected: String,
        snap: TargetIdentitySnapshot,
        isExplicitCommand: Bool = true
    ) -> CommandSelectionProbe? {
        let role = stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        guard role != "AXWebArea", role != "AXSecureTextField" else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue,
              let fullValue = stringAttribute(element, kAXValueAttribute as CFString) else {
            return nil
        }
        var rangeRef: CFTypeRef?
        var cfRange = CFRange(location: kCFNotFound, length: 0)
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let axVal = rangeRef.flatMap({ CFGetTypeID($0) == AXValueGetTypeID() ? $0 : nil }),
              AXValueGetValue(unsafeDowncast(axVal, to: AXValue.self), .cfRange, &cfRange) else {
            return nil
        }
        let units = Array(fullValue.utf16)
        guard let checked = UTF16RangeValidator.validate(
            location: cfRange.location,
            length: cfRange.length,
            units: units,
            requireNonEmpty: true
        ),
              UTF16RangeValidator.sliceEquals(units: units, range: checked, expected: selected) else {
            return nil
        }
        let writableSnap = TargetIdentitySnapshot(
            capturedGeneration: snap.capturedGeneration,
            pid: snap.pid,
            windowToken: snap.windowToken,
            elementToken: snap.elementToken,
            securityBlocked: false,
            accessibilityTrusted: snap.accessibilityTrusted,
            postEventAccess: snap.postEventAccess,
            axObservation: .observedText(fullUnits: units, checkedRange: checked, supportsDirectAXWrite: true)
        )
        return CommandSelectionProbe(
            snapshot: .verifiedEditable(fullUnits: units, text: selected, checkedRange: checked),
            capturedSnapshot: writableSnap,
            isEditablePasteCandidate: false,
            isExplicitCommand: isExplicitCommand
        )
    }

    static func isEditableCommandTarget(element: AXUIElement) -> Bool {
        let role = stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        if role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" {
            return true
        }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
           settable.boolValue {
            return true
        }
        return false
    }
}
