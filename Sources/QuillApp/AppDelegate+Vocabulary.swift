import Foundation
import QuillCore

extension AppDelegate {
    func attachVocabularyHooks(to vm: SettingsViewModel) {
        vm.vocabularyAuditor = { [weak self] in
            self?.runVocabularyAudit(manual: true)
        }
        vm.applyVocabularyAuditing(isAuditingVocabulary)
    }

    func backfillHotwordHitsIfNeeded() {
        let current = snapshotCache.vocabulary()
        guard !current.didBackfillHitsFromHistory else { return }
        let history = (try? store.loadHistory()) ?? []
        if let updated = try? store.updateVocabulary({ $0.backfillHits(from: history) }) {
            snapshotCache.setVocabulary(updated)
        }
    }

    func recordHotwordHits(in text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let updated = try? store.updateVocabulary({ _ = $0.recordHits(in: text) }) {
            snapshotCache.setVocabulary(updated)
            activeSettingsVM?.refreshHotwords()
        }
    }

    func mergeExtractedHotwords(_ terms: [String]) {
        guard !terms.isEmpty else { return }
        guard let updated = try? store.updateVocabulary({ _ = $0.merge(terms, source: .auto) }) else {
            return
        }
        snapshotCache.setVocabulary(updated)
        activeSettingsVM?.refreshHotwords()
        if updated.needsAutoAudit {
            runVocabularyAudit(manual: false)
        }
    }

    func applyHotwordRetirements(_ suggestions: [VocabularyRetirementSuggestion]) {
        guard !suggestions.isEmpty else { return }
        guard let updated = try? store.updateVocabulary({ vocab in
            for item in suggestions {
                vocab.retire(
                    item.term,
                    reason: item.reason,
                    supersededBy: item.supersededBy,
                    confidence: item.confidence
                )
            }
        }) else { return }
        snapshotCache.setVocabulary(updated)
        activeSettingsVM?.refreshHotwords()
    }

    func runVocabularyAudit(manual: Bool) {
        guard !paths.isTestMode, !isAuditingVocabulary else { return }
        let cfg = snapshotCache.config()
        let vocab = snapshotCache.vocabulary()
        guard cfg.llmEnabled, !vocab.unlockedEntries.isEmpty else {
            if manual {
                publishHotwordStatus("当前无未锁定热词需要整理")
            }
            return
        }
        isAuditingVocabulary = true
        activeSettingsVM?.applyVocabularyAuditing(true)
        if manual {
            publishHotwordStatus("正在调用 Decision 2 整理词典…")
        }
        let client = MagpieCleanupClient(
            transport: networkAdapter,
            googleDecisionCredentials: credentialStore
        )
        let request = VocabularyAuditRequest(entries: vocab.entries)
        Task.detached(priority: .utility) { [weak self] in
            let outcome = await client.auditVocabulary(request, config: cfg)
            await MainActor.run { [weak self] in
                self?.finishVocabularyAudit(outcome, manual: manual)
            }
        }
    }

    private func finishVocabularyAudit(_ outcome: VocabularyAuditOutcome, manual: Bool) {
        isAuditingVocabulary = false
        activeSettingsVM?.applyVocabularyAuditing(false)
        guard outcome.succeeded else {
            if manual {
                publishHotwordStatus("词典整理失败 · 请检查 Decision 2 配置与网络")
            }
            return
        }
        var retiredCount = 0
        if let updated = try? store.updateVocabulary({ vocab in
            for item in outcome.retired where vocab.retire(
                item.term,
                reason: item.reason,
                supersededBy: item.supersededBy,
                confidence: item.confidence
            ) {
                retiredCount += 1
            }
            vocab.markAuditCompleted()
        }) {
            snapshotCache.setVocabulary(updated)
            activeSettingsVM?.refreshHotwords()
        }
        let prefix = manual ? "手动整理完成" : "自动整理完成"
        if retiredCount > 0 {
            publishHotwordStatus("\(prefix)：移出 \(retiredCount) 个低质/冗余词至淘汰列表")
        } else {
            publishHotwordStatus("\(prefix)：词典状态良好，无需淘汰")
        }
    }

    private func publishHotwordStatus(_ text: String) {
        lastHotwordStatusText = text
        activeSettingsVM?.updateHotwordStatus(text)
    }
}
