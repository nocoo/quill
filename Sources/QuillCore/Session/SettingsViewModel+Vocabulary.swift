import Foundation

public extension SettingsViewModel {
    func addHotword(_ raw: String) {
        if let mapping = HotwordVocabulary.parseMapping(raw) {
            updateVocabulary {
                $0.mergeMapping(wrong: mapping.wrong, right: mapping.right, source: .manual)
            }
        } else {
            updateVocabulary {
                $0.merge([raw], source: .manual, locked: true)
            }
        }
    }

    func removeHotword(_ term: String) {
        updateVocabulary { $0.remove(term) }
    }

    func toggleHotwordLock(_ term: String) {
        updateVocabulary { $0.toggleLocked(term) }
    }

    func rescueRetiredHotword(_ term: String) {
        updateVocabulary { $0.rescue(term) }
    }

    func removeRetiredHotword(_ term: String) {
        updateVocabulary { $0.removeRetired(term) }
    }

    func clearRetiredHotwords() {
        updateVocabulary { $0.clearRetired() }
    }

    func removeMapping(wrong: String) {
        updateVocabulary { $0.removeMapping(wrong: wrong) }
    }

    func clearHotwords() {
        updateVocabulary { $0.clear() }
    }

    func runVocabularyAuditNow() {
        guard !isAuditingVocabulary else { return }
        vocabularyAuditor?()
    }

    func applyVocabularyAuditing(_ active: Bool) {
        isAuditingVocabulary = active
    }

    var canRunVocabularyAudit: Bool {
        !isAuditingVocabulary && config.llmEnabled && hotwordEntries.contains { !$0.isLocked }
    }
}
