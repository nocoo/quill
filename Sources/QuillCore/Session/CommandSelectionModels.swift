import Foundation

public enum CommandSelectionLimits {
    public static let maxScalars = 8_000
    public static let maxUTF16Units = 16_000
    public static let maxUTF8Bytes = 32_768

    public static func exceedsLimit(_ text: String) -> Bool {
        text.unicodeScalars.count > maxScalars
            || text.utf16.count > maxUTF16Units
            || text.utf8.count > maxUTF8Bytes
    }
}

public enum SelectionSnapshot: Sendable, Equatable {
    case none
    case verifiedEditable(fullUnits: [UInt16], text: String, checkedRange: CheckedRange)
    case verifiedReadOnly(text: String)
    case unsupportedByAX
}

public struct CommandSelectionProbe: Sendable, Equatable {
    public let snapshot: SelectionSnapshot
    public let capturedSnapshot: TargetIdentitySnapshot
    public let isEditablePasteCandidate: Bool
    public let isExplicitCommand: Bool
    public let rejectionMessage: String?

    public init(
        snapshot: SelectionSnapshot,
        capturedSnapshot: TargetIdentitySnapshot,
        isEditablePasteCandidate: Bool = false,
        isExplicitCommand: Bool = true,
        rejectionMessage: String? = nil
    ) {
        self.snapshot = snapshot
        self.capturedSnapshot = capturedSnapshot
        self.isEditablePasteCandidate = isEditablePasteCandidate
        self.isExplicitCommand = isExplicitCommand
        self.rejectionMessage = rejectionMessage
    }

    public var selectedText: String? {
        switch snapshot {
        case .verifiedEditable(_, let text, _), .verifiedReadOnly(let text):
            return text
        case .none, .unsupportedByAX:
            return nil
        }
    }

    public var isDirectAXWritable: Bool {
        if case .verifiedEditable = snapshot { return true }
        return false
    }
}

public struct CommandTargetContext: Sendable, Equatable {
    public let selectedText: String
    public let isDirectAXWritable: Bool
    public let allowsVerifiedPasteReplace: Bool
    public let isExplicitCommand: Bool
    public let capturedSnapshot: TargetIdentitySnapshot

    public init(
        selectedText: String,
        isDirectAXWritable: Bool,
        allowsVerifiedPasteReplace: Bool,
        isExplicitCommand: Bool = true,
        capturedSnapshot: TargetIdentitySnapshot
    ) {
        self.selectedText = selectedText
        self.isDirectAXWritable = isDirectAXWritable
        self.allowsVerifiedPasteReplace = allowsVerifiedPasteReplace
        self.isExplicitCommand = isExplicitCommand
        self.capturedSnapshot = capturedSnapshot
    }
}
