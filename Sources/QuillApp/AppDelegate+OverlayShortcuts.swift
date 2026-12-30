import AppKit
import Foundation
import QuillCore

extension AppDelegate {
    func syncConfirmKeyInterception() {
        let cfg = snapshotCache.config()
        let connected = remoteControlManager.status.isDeviceConnected
            || audioAdapter.currentActiveDeviceUID() == AudioInputDeviceInfo.xiaomiRemoteBLEUID
        let active = RemoteConfirmStopPolicy.shouldInterceptReturn(
            remoteEnabled: cfg.remoteControlEnabled,
            remoteConnected: connected,
            shortcutState: coordinator.currentShortcutState,
            hasCommitablePreview: coordinator.hasCommitablePreview
        )
        hotkeyAdapter.setConfirmStopActive(active)
    }

    func syncFeedbackCopyShortcut() {
        let vm = coordinator.islandVM
        let active = FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: coordinator.currentShortcutState,
            isPersistentFeedback: vm.isPersistentFeedback,
            hasCopyableText: vm.pendingCopyText != nil,
            hasCopied: vm.hasCopiedPendingText
        )
        hotkeyAdapter.setCopyShortcutActive(active)
    }

    func handleIdleFeedbackEscape(_ event: ShortcutEvent) -> Bool {
        guard case .escapeDown(let isAutoRepeat) = event,
              coordinator.currentShortcutState == .idle,
              case .feedback = coordinator.islandVM.phase else {
            return false
        }
        if !isAutoRepeat {
            islandController.dismissFeedbackNow()
        }
        return true
    }

    func handleIdleFeedbackCopy(_ event: ShortcutEvent) -> Bool {
        guard case .copyFeedbackShortcutDown(let isAutoRepeat) = event else {
            return false
        }
        guard !isAutoRepeat,
              FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
                  shortcutState: coordinator.currentShortcutState,
                  isPersistentFeedback: coordinator.islandVM.isPersistentFeedback,
                  hasCopyableText: coordinator.islandVM.pendingCopyText != nil,
                  hasCopied: coordinator.islandVM.hasCopiedPendingText
              ) else {
            return true
        }
        performPendingCopy()
        return true
    }

    func performPendingCopy() {
        guard coordinator.islandVM.markPendingTextCopied(),
              let text = coordinator.islandVM.pendingCopyText else {
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        syncFeedbackCopyShortcut()
        if snapshotCache.config().soundEffectsEnabled {
            audioCueAdapter.play(.copy)
        }
        let toastGen = coordinator.islandVM.toastGeneration
        islandController.scheduleToastDismiss(toastGeneration: toastGen, after: 0.85)
    }
}
