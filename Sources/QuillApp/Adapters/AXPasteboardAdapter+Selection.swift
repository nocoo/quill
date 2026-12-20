import AppKit
import ApplicationServices
import Carbon
import Foundation
import QuillCore

extension AXPasteboardAdapter {
    func readSelectedText() -> String? {
        guard !IsSecureEventInputEnabled(),
              AXIsProcessTrusted(),
              let ctx = Self.currentFocusedContext(),
              Self.stringAttribute(ctx.element, kAXSubroleAttribute as CFString) != "AXSecureTextField" else {
            return nil
        }
        return Self.extractSelectedText(from: ctx.element, appElement: ctx.app)?.text
    }

    func probeCommandSelection(generation: UInt64, isExplicitCommand: Bool = true) -> CommandSelectionProbe {
        let baseSnap = liveSnapshot()
        let snap = baseSnap.withGeneration(generation)
        if snap.securityBlocked {
            lastSelectionDiagnostic = "sel=blocked"
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand,
                rejectionMessage: "安全输入已锁定 · 无法读取选区"
            )
        }
        guard snap.accessibilityTrusted,
              let ctx = Self.currentFocusedContext() else {
            lastSelectionDiagnostic = "sel=noAX"
            return CommandSelectionProbe(
                snapshot: .unsupportedByAX,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand
            )
        }
        let extracted = Self.extractSelectedText(from: ctx.element, appElement: ctx.app)
        let selected = extracted?.text ?? ""
        guard !selected.isEmpty else {
            lastSelectionDiagnostic = "sel=0 src=none"
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand
            )
        }
        let src = extracted?.source ?? "unknown"
        lastSelectionDiagnostic = "sel=\(selected.count) src=\(src)"
        if CommandSelectionLimits.exceedsLimit(selected) {
            return CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand,
                rejectionMessage: "选区超过 8000 字上限 · 请分段选择"
            )
        }
        let editable = Self.isEditableCommandTarget(element: ctx.element)
        return CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: selected),
            capturedSnapshot: snap,
            isEditablePasteCandidate: editable && snap.windowToken != nil && snap.elementToken != nil,
            isExplicitCommand: isExplicitCommand
        )
    }

    private static func extractSelectedText(
        from element: AXUIElement,
        appElement: AXUIElement
    ) -> (text: String, source: String)? {
        if let direct = stringAttribute(element, kAXSelectedTextAttribute as CFString), !direct.isEmpty {
            return (direct, "axSel")
        }
        if let range = selectedCFRange(from: element), range.length > 0 {
            if let param = stringForRange(element: element, range: range), !param.isEmpty {
                return (param, "rangeParam")
            }
            if let sliced = sliceValue(element: element, range: range), !sliced.isEmpty {
                return (sliced, "valSlice")
            }
        }
        if let appDirect = stringAttribute(appElement, kAXSelectedTextAttribute as CFString), !appDirect.isEmpty {
            return (appDirect, "appSel")
        }
        return nil
    }

    private static func selectedCFRange(from element: AXUIElement) -> CFRange? {
        var rangeRef: CFTypeRef?
        var cfRange = CFRange(location: kCFNotFound, length: 0)
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let axVal = rangeRef.flatMap({ CFGetTypeID($0) == AXValueGetTypeID() ? $0 : nil }),
           AXValueGetValue(unsafeDowncast(axVal, to: AXValue.self), .cfRange, &cfRange),
           cfRange.length > 0 {
            return cfRange
        }
        var rangesRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangesAttribute as CFString, &rangesRef) == .success,
           let array = rangesRef as? [AnyObject] {
            for item in array where CFGetTypeID(item) == AXValueGetTypeID() {
                var candidate = CFRange(location: kCFNotFound, length: 0)
                if AXValueGetValue(unsafeDowncast(item, to: AXValue.self), .cfRange, &candidate),
                   candidate.length > 0 {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func stringForRange(element: AXUIElement, range: CFRange) -> String? {
        var copy = range
        guard let axRange = AXValueCreate(.cfRange, &copy) else { return nil }
        var outRef: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &outRef
        )
        guard err == .success else { return nil }
        return outRef as? String
    }

    private static func sliceValue(element: AXUIElement, range: CFRange) -> String? {
        guard let fullValue = stringAttribute(element, kAXValueAttribute as CFString) else { return nil }
        let units = Array(fullValue.utf16)
        guard let checked = UTF16RangeValidator.validate(
            location: range.location,
            length: range.length,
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
        if role != "AXWebArea", role != "AXSecureTextField",
           AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
           settable.boolValue {
            return true
        }
        return false
    }
}
