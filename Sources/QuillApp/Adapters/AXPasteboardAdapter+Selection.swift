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
        return Self.extractSelectedText(from: ctx.element, appElement: ctx.app).text
    }

    func probeCommandSelection(generation: UInt64, isExplicitCommand: Bool = true) -> CommandSelectionProbe {
        let snap = liveSnapshot().withGeneration(generation)
        if snap.securityBlocked {
            lastSelectionDiagnostic = "sel=blocked"
            return Self.rejectedProbe(snap, isExplicitCommand, "安全输入已锁定 · 无法读取选区")
        }
        guard snap.accessibilityTrusted, let ctx = Self.currentFocusedContext() else {
            lastSelectionDiagnostic = "sel=noAX"
            return CommandSelectionProbe(
                snapshot: .unsupportedByAX,
                capturedSnapshot: snap,
                isExplicitCommand: isExplicitCommand
            )
        }
        guard Self.stringAttribute(ctx.element, kAXSubroleAttribute as CFString) != "AXSecureTextField" else {
            lastSelectionDiagnostic = "sel=secure"
            return Self.rejectedProbe(snap, isExplicitCommand, "安全输入已锁定 · 无法读取选区")
        }
        let extracted = Self.extractSelectedText(from: ctx.element, appElement: ctx.app)
        let selected = extracted.text ?? ""
        guard !selected.isEmpty else {
            lastSelectionDiagnostic = "sel=0 src=\(extracted.source)"
            return CommandSelectionProbe(snapshot: .none, capturedSnapshot: snap, isExplicitCommand: isExplicitCommand)
        }
        lastSelectionDiagnostic = "sel=\(selected.count) src=\(extracted.source)"
        if CommandSelectionLimits.exceedsLimit(selected) {
            return Self.rejectedProbe(snap, isExplicitCommand, "选区超过 8000 字上限 · 请分段选择")
        }
        let editable = Self.isEditableCommandTarget(element: ctx.element)
        return CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: selected),
            capturedSnapshot: snap,
            isEditablePasteCandidate: editable && snap.windowToken != nil && snap.elementToken != nil,
            isExplicitCommand: isExplicitCommand
        )
    }

    private static func rejectedProbe(
        _ snap: TargetIdentitySnapshot,
        _ isExplicitCommand: Bool,
        _ message: String
    ) -> CommandSelectionProbe {
        CommandSelectionProbe(
            snapshot: .none,
            capturedSnapshot: snap,
            isExplicitCommand: isExplicitCommand,
            rejectionMessage: message
        )
    }

    private static func extractSelectedText(
        from element: AXUIElement,
        appElement: AXUIElement
    ) -> (text: String?, source: String) {
        var directRef: CFTypeRef?
        let directErr = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &directRef)
        if directErr == .apiDisabled {
            return (nil, "apiDisabled")
        }
        if directErr == .success, let direct = directRef as? String, !direct.isEmpty {
            return (direct, "axSel")
        }
        if let marker = webMarkerSelection(from: element), !marker.isEmpty {
            return (marker, "marker")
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
        return (nil, "none(\(directErr.rawValue))")
    }

    private static func webMarkerSelection(from element: AXUIElement) -> String? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextMarkerRangeAttribute as CFString,
            &rangeRef
        ) == .success,
              let range = rangeRef,
              CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else {
            return nil
        }
        var outRef: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForTextMarkerRangeParameterizedAttribute as CFString,
            range,
            &outRef
        )
        guard err == .success else { return nil }
        return outRef as? String
    }

    static func warmAccessibilityTreeIfNeeded(for app: NSRunningApplication?) {
        guard AXIsProcessTrusted(), let app, !app.isTerminated else { return }
        let kind = appAccessibilityKind(for: app)
        guard kind.isElectronOrChromium || kind.needsEnhancedUI else { return }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? ""
        let queue = DispatchQueue.global(qos: .utility)
        let activate: @Sendable () -> Void = {
            // Re-verify process identity across relaunches before writing AX flags.
            guard AXIsProcessTrusted(),
                  let live = NSRunningApplication(processIdentifier: pid),
                  live.isActive, !live.isTerminated,
                  (live.bundleIdentifier ?? "") == bundleID else { return }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.5)
            if kind.isElectronOrChromium {
                _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            if kind.needsEnhancedUI {
                _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }
        queue.async(execute: activate)
        if delayedReOptInBundleIDs.contains(bundleID) {
            // VS Code and forks can acknowledge the first opt-in before the editor exposes selections.
            queue.asyncAfter(deadline: .now() + 2.5, execute: activate)
        }
    }

    static func appAccessibilityKind(
        for app: NSRunningApplication
    ) -> (isElectronOrChromium: Bool, needsEnhancedUI: Bool) {
        let bundleID = app.bundleIdentifier ?? ""
        let isChromium = chromiumBrowserBundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        let isGecko = geckoBrowserBundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        let isElectron = isChromium || isElectronBundle(url: app.bundleURL)
        return (isElectron, isChromium || isGecko)
    }

    private static let chromiumBrowserBundleIDs: [String] = [
        "com.google.Chrome",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",
        "com.operasoftware.Opera"
    ]

    private static let geckoBrowserBundleIDs: [String] = [
        "org.mozilla.firefox",
        "org.mozilla.nightly",
        "app.zen-browser.zen"
    ]

    private static let delayedReOptInBundleIDs: Set<String> = [
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92"
    ]

    private static func isElectronBundle(url: URL?) -> Bool {
        guard let url else { return false }
        let framework = url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path)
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
