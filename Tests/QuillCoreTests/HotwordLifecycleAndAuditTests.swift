import Foundation
import QuillCore
import Testing

private struct AuditCallRecord: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

private final class AuditMockTransport: BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AuditCallRecord] = []
    private let handler: @Sendable (URL, [String: String], Data) throws -> (Int, Data)

    init(_ handler: @escaping @Sendable (URL, [String: String], Data) throws -> (Int, Data)) {
        self.handler = handler
    }

    var calls: [AuditCallRecord] { lock.withLock { recorded } }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        lock.withLock { recorded.append(AuditCallRecord(url: url, headers: headers, body: body)) }
        return try handler(url, headers, body)
    }
}

private struct AuditGoogleCreds: GoogleDecisionCredentialProviding {
    let apiKey: String?
    func resolveGoogleDecision() -> ResolvedDecisionCredentials {
        ResolvedDecisionCredentials(
            baseURL: "http://127.0.0.1:8899/v1beta",
            apiKey: apiKey,
            source: apiKey == nil ? .unset : .magpieConfig
        )
    }
}

private final class AuditVocabStore: QuillConfigStoreProviding, HotwordStoreProviding, @unchecked Sendable {
    var config = QuillConfig(llmEnabled: true)
    var vocab = HotwordVocabulary()
    func isConfigDirectoryHealthy() -> Bool { true }
    func loadConfig() throws -> QuillConfig { config }
    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        try transform(&config)
        return config
    }
    func loadVocabulary() throws -> HotwordVocabulary { vocab }
    func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
        try transform(&vocab)
        return vocab
    }
}

private final class OverlapStubProcessor: TranscriptPostProcessor, @unchecked Sendable {
    let outcome: PostEditDecisionOutcome
    private let lock = NSLock()
    private var captured: PostEditDecisionRequest?

    init(outcome: PostEditDecisionOutcome) { self.outcome = outcome }
    var lastRequest: PostEditDecisionRequest? { lock.withLock { captured } }

    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult {
        CleanupResult(text: batchText ?? rtText ?? "", outcome: .cleaned, candidateTerms: ["Base CI", "Google"])
    }

    func selectWithDecision(
        rtText: String,
        batchText: String,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> CleanupResult { CleanupResult(text: batchText, outcome: .skipped) }

    func evaluatePostEdit(
        _ request: PostEditDecisionRequest,
        config: QuillConfig
    ) async -> PostEditDecisionOutcome {
        lock.withLock { captured = request }
        return outcome
    }
}

@Suite("HotwordLifecycleAndAudit")
struct HotwordLifecycleAndAuditTests {
    @Test("HotwordVocabulary enforces locking, retired blocklist, rescue auto-lock, and audit counters")
    func lockingRetireRescueAndCounters() throws {
        var vocab = HotwordVocabulary()
        let manual = vocab.merge(["WorkIQ"], source: .manual)
        #expect(manual == ["WorkIQ"] && vocab.entries.first?.isLocked == true && vocab.autoTermsSinceLastAudit == 0)

        // Locked term is immune to auto casing overwrite and AI retirement.
        _ = vocab.merge(["WORKIQ"], source: .auto)
        #expect(vocab.entries.first?.term == "WorkIQ")
        let retiredLocked = vocab.retire("WorkIQ", reason: .generic, confidence: 0.99)
        #expect(!retiredLocked)

        // Auto terms count toward the 20-term audit threshold.
        let twenty = (1...20).map { "AutoTerm\($0)" }
        _ = vocab.merge(twenty, source: .auto)
        #expect(vocab.autoTermsSinceLastAudit == 20 && vocab.needsAutoAudit)
        vocab.markAuditCompleted()
        #expect(!vocab.needsAutoAudit && vocab.autoTermsSinceLastAudit == 0 && vocab.lastAuditAt != nil)

        // Retiring unlocked term moves it to retired pool and blocks auto re-insertion.
        _ = vocab.recordHits(in: "Use AutoTerm1 and WorkIQ today")
        let retiredAuto1 = vocab.retire(
            "AutoTerm1",
            reason: .redundant,
            supersededBy: "AutoTerm Suite",
            confidence: 0.91
        )
        #expect(retiredAuto1)
        #expect(vocab.retired.first?.hitCount == 1)
        #expect(vocab.retired.first?.reasonSummary == "冗余 · 被 AutoTerm Suite 替代")
        let blockedAutoReadd = vocab.merge(["AutoTerm1"], source: .auto)
        #expect(blockedAutoReadd.isEmpty)

        // Rescuing restores hitCount and locks permanently.
        let rescuedAuto1 = vocab.rescue("AutoTerm1")
        #expect(rescuedAuto1)
        let rescued = try #require(vocab.entries.first { $0.term == "AutoTerm1" })
        #expect(rescued.isLocked && rescued.hitCount == 1 && vocab.retired.isEmpty)

        // Manual merge also promotes retired term out of retired list.
        vocab.setLocked("AutoTerm2", locked: false)
        let retiredAuto2 = vocab.retire("AutoTerm2", reason: .noise, confidence: 0.92)
        #expect(retiredAuto2)
        #expect(vocab.retired.first?.reasonSummary == "噪声")
        _ = vocab.merge(["AutoTerm2"], source: .manual)
        #expect(vocab.retired.isEmpty && vocab.entries.first { $0.term == "AutoTerm2" }?.isLocked == true)

        vocab.toggleLocked("AutoTerm2")
        #expect(vocab.entries.first { $0.term == "AutoTerm2" }?.isLocked == false)
        let retiredAuto2Again = vocab.retire("AutoTerm2", reason: .generic)
        #expect(retiredAuto2Again)
        vocab.removeRetired("AutoTerm2")
        #expect(vocab.retired.isEmpty)
        let retiredAuto3 = vocab.retire("AutoTerm3", reason: .overflow)
        #expect(retiredAuto3)
        vocab.clearRetired()
        #expect(vocab.retired.isEmpty)

        #expect(HotwordSource.manual.label == "手动" && HotwordSource.auto.label == "自动")
        #expect(HotwordSource.correction.label == "纠错" && HotwordRetireReason.overflow.label == "超限")
        #expect(HotwordSortOrder.heat.title == "热度" && HotwordSortOrder.recent.title == "最近使用")
        #expect(HotwordSortOrder.newest.title == "最近添加" && HotwordSortOrder.name.title == "名称")
    }

    @Test("HotwordVocabulary overflow eviction protects locked terms and evicts coldest unlocked entries")
    func overflowProtectsLockedTerms() {
        var vocab = HotwordVocabulary()
        _ = vocab.merge(["PinnedCore"], source: .manual, locked: true)
        let batch = (0..<505).map { "Item\($0)" }
        _ = vocab.merge(batch, source: .auto)
        #expect(vocab.entries.count == HotwordVocabulary.maxTerms)
        #expect(vocab.entries.contains { $0.term == "PinnedCore" && $0.isLocked })
        #expect(vocab.retired.count == 6 && vocab.retired.allSatisfy { $0.reason == .overflow })
        #expect(!vocab.terms.contains("Item0") && vocab.stablePromptTerms == vocab.terms.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        })
    }

    @Test("Longest-match hit tracking avoids sub-word double counting, enforces ASCII boundaries, and backfills once")
    func longestMatchHitsBackfillAndSorting() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(3_600)
        var vocab = HotwordVocabulary(entries: [
            HotwordEntry(term: "Base CI", createdAt: t0),
            HotwordEntry(term: "Base", createdAt: t0),
            HotwordEntry(term: "CI", createdAt: t0),
            HotwordEntry(term: "cl", createdAt: t0),
            HotwordEntry(term: "AX 接口", createdAt: t0),
            HotwordEntry(term: "Larky", createdAt: t0, isLocked: true)
        ])

        // "Base CI" consumes span so "Base" and "CI" do not double-count; "cl" ignores "cleanup".
        let matched = vocab.recordHits(in: "把 Base CI 和 AX 接口 cleanup 一下，Base CI 很稳", at: t1)
        #expect(Set(matched) == Set(["Base CI", "AX 接口"]))
        let hits = Dictionary(uniqueKeysWithValues: vocab.entries.map { ($0.term, $0.hitCount) })
        #expect(hits["Base CI"] == 1 && hits["Base"] == 0 && hits["CI"] == 0 && hits["cl"] == 0)

        let history = [
            DictationHistoryEntry(
                createdAt: t0.addingTimeInterval(60),
                engineMode: .hybrid,
                strategyLabel: "Hybrid",
                finalText: "Base CI 迁移完成",
                insertionStatus: "已插入",
                insertionSucceeded: true
            ),
            DictationHistoryEntry(
                createdAt: t0.addingTimeInterval(120),
                engineMode: .hybrid,
                strategyLabel: "Hybrid",
                finalText: "再看一次 Base CI 和 Larky",
                insertionStatus: "已插入",
                insertionSucceeded: true
            )
        ]
        vocab.backfillHits(from: history)
        #expect(vocab.didBackfillHitsFromHistory)
        #expect(vocab.entries.first { $0.term == "Base CI" }?.hitCount == 3)
        #expect(vocab.entries.first { $0.term == "Larky" }?.hitCount == 1)
        // Second call is a no-op.
        vocab.backfillHits(from: history)
        #expect(vocab.entries.first { $0.term == "Base CI" }?.hitCount == 3)

        // Overlap detection ignores locked terms.
        let overlaps = vocab.overlappingUnlockedTerms(for: ["Base CI Pro", "Larky Cloud"])
        #expect(overlaps.contains(VocabularyOverlapCheck(existing: "Base CI", candidate: "Base CI Pro")))
        #expect(!overlaps.contains { $0.existing == "Larky" })

        // Heat levels & sorting modes.
        #expect(HotwordHeatLevel.from(hitCount: 0) == .cold && HotwordHeatLevel.from(hitCount: 2) == .warm)
        #expect(HotwordHeatLevel.from(hitCount: 4) == .active && HotwordHeatLevel.from(hitCount: 10) == .hot)
        #expect(HotwordHeatLevel.from(hitCount: 15) == .blazing && HotwordHeatLevel.cold < .blazing)
        let byHeat = HotwordVocabulary.sortAndFilter(vocab.entries, query: "", order: .heat, referenceDate: t1)
        #expect(byHeat.first?.term == "Base CI")
        let byName = HotwordVocabulary.sortAndFilter(vocab.entries, query: "base", order: .name, referenceDate: t1)
        #expect(byName.map(\.term) == ["Base", "Base CI"])
        _ = HotwordVocabulary.sortAndFilter(vocab.entries, query: "", order: .recent, referenceDate: t1)
        _ = HotwordVocabulary.sortAndFilter(vocab.entries, query: "", order: .newest, referenceDate: t1)
    }

    @Test("Decision 2 incremental overlap retires superseded unlocked sub-words on Google Native and Magpie")
    func incrementalOverlapDecisionBothRoutes() async {
        let googleJSON = #"""
        {"answers":{
            "term_0":{"choice":"save_hotword","confidence":0.66},
            "term_1":{"choice":"redundant_with_existing","confidence":0.87},
            "overlap_0":{"choice":"prune_redundant","confidence":0.91},
            "overlap_1":{"choice":"prune_generic","confidence":0.82}
        }}
        """#
        let googleTransport = AuditMockTransport { _, _, _ in (200, Data(googleJSON.utf8)) }
        let googleClient = MagpieCleanupClient(
            transport: googleTransport,
            googleDecisionCredentials: AuditGoogleCreds(apiKey: "AIzaSyTest1234567890")
        )
        let req = PostEditDecisionRequest(
            originalText: "Base CI 上线",
            editedText: "Base CI 上线",
            candidates: ["Base CI", "Larky"],
            existingVocabulary: ["Base", "Decision", "WorkIQ"],
            lockedTerms: ["workiq"],
            overlappingExisting: [
                VocabularyOverlapCheck(existing: "Base", candidate: "Base CI"),
                VocabularyOverlapCheck(existing: "Decision", candidate: "Decision 2")
            ]
        )
        let cfg = QuillConfig(llmEnabled: true, decisionRoute: .googleNative)
        let googleOut = await googleClient.evaluatePostEdit(req, config: cfg)
        #expect(googleOut.keptTerms == ["Base CI"])
        #expect(googleOut.retiredTerms.count == 2)
        #expect(googleOut.retiredTerms[0].term == "Base" && googleOut.retiredTerms[0].supersededBy == "Base CI")
        #expect(googleOut.retiredTerms[1].term == "Decision" && googleOut.retiredTerms[1].reason == .generic)
        let sentBody = String(bytes: googleTransport.calls[0].body, encoding: .utf8) ?? ""
        #expect(sentBody.contains("Existing Vocabulary:") && sentBody.contains("WorkIQ [locked]"))

        // Magpie fallback route + safety guard: do not retire as redundant if superseding compound wasn't approved.
        let magpieJSON = #"""
        {"answers":[
            {"choice":"generic_word","confidence":0.90},
            {"choice":"redundant_with_existing","confidence":0.88},
            {"choice":"prune_redundant","confidence":0.92},
            {"choice":"prune_noise","confidence":0.85}
        ]}
        """#
        let magpieTransport = AuditMockTransport { _, _, _ in (200, Data(magpieJSON.utf8)) }
        let magpieOut = await MagpieCleanupClient(transport: magpieTransport).evaluatePostEdit(
            req,
            config: QuillConfig(llmEnabled: true, decisionRoute: .magpieProxy)
        )
        #expect(magpieOut.keptTerms.isEmpty)
        #expect(magpieOut.retiredTerms.map(\.term) == ["Decision"])
        #expect(magpieOut.retiredTerms.first?.reason == .noise)
    }

    @Test("Decision 2 full-dictionary audit queries only unlocked entries and falls back to Magpie")
    func fullDictionaryAuditAndFallback() async {
        let entries = [
            HotwordEntry(term: "WorkIQ", hitCount: 0, isLocked: true),
            HotwordEntry(term: "Base CI", hitCount: 3, isLocked: false),
            HotwordEntry(term: "Base", hitCount: 1, isLocked: false),
            HotwordEntry(term: "fn", hitCount: 0, isLocked: false)
        ]
        let googleJSON = #"""
        {"answers":{
            "audit_0":{"choice":"keep_hotword","confidence":0.91},
            "audit_1":{"choice":"prune_redundant","confidence":0.86},
            "audit_2":{"choice":"prune_noise","confidence":0.94}
        }}
        """#
        let googleTransport = AuditMockTransport { _, _, _ in (200, Data(googleJSON.utf8)) }
        let client = MagpieCleanupClient(
            transport: googleTransport,
            googleDecisionCredentials: AuditGoogleCreds(apiKey: "AIzaSyAuditKey123456")
        )
        let req = VocabularyAuditRequest(entries: entries)
        let out = await client.auditVocabulary(req, config: QuillConfig(llmEnabled: true, decisionRoute: .googleNative))
        #expect(out.succeeded && out.backend == .googleText && out.auditedCount == 3)
        #expect(out.retired.map(\.term) == ["Base", "fn"])
        let body = String(bytes: googleTransport.calls[0].body, encoding: .utf8) ?? ""
        #expect(body.contains("WorkIQ (hits=0 [locked])") && !body.contains("Should 'WorkIQ'"))

        // Google 503 falls back cleanly to Magpie /v1/decisions.
        let magpieJSON = #"""
        {"answers":[
            {"choice":"keep_hotword","confidence":0.88},
            {"choice":"prune_generic","confidence":0.81},
            {"choice":"prune_noise","confidence":0.50}
        ]}
        """#
        let fallbackTransport = AuditMockTransport { url, _, _ in
            url.port == 8_899 ? (503, Data()) : (200, Data(magpieJSON.utf8))
        }
        let fbClient = MagpieCleanupClient(
            transport: fallbackTransport,
            googleDecisionCredentials: AuditGoogleCreds(apiKey: "AIzaSyAuditKey123456")
        )
        let fbOut = await fbClient.auditVocabulary(
            req,
            config: QuillConfig(llmEnabled: true, decisionRoute: .googleNative)
        )
        #expect(fbOut.succeeded && fbOut.backend == .magpie && fbOut.retired.map(\.term) == ["Base"])

        let lockedOnly = await client.auditVocabulary(
            VocabularyAuditRequest(entries: [HotwordEntry(term: "OnlyLocked", isLocked: true)]),
            config: QuillConfig(llmEnabled: true)
        )
        #expect(lockedOnly.succeeded && lockedOnly.auditedCount == 0)
    }

    @Test("Coordinator records dictation hits, excludes retired terms, and surfaces retired overlap results")
    @MainActor
    func coordinatorHitsAndOverlapRetirements() async {
        let vocab = HotwordVocabulary(
            entries: [HotwordEntry(term: "Base", isLocked: false)],
            retired: [RetiredHotwordEntry(term: "Google", reason: .generic)]
        )
        let suggestion = VocabularyRetirementSuggestion(
            term: "Base",
            reason: .redundant,
            supersededBy: "Base CI",
            confidence: 0.9
        )
        let proc = OverlapStubProcessor(outcome: PostEditDecisionOutcome(
            keptTerms: ["Base CI"],
            retiredTerms: [suggestion],
            backend: .googleText
        ))
        let snap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: snap)
        let batchStub = HistoryBatchStub(result: .usable(text: "更新 Base CI 和 Google", completeness: .complete))
        let vocabSnap: @Sendable () -> HotwordVocabulary = { vocab }
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in batchStub },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport(),
            postProcessor: proc,
            vocabularySnapshotProvider: vocabSnap
        )
        var committed = ""
        var retired: [VocabularyRetirementSuggestion] = []
        var summary = ""
        coord.onDictationCommitted = { committed = $0 }
        coord.onHotwordsRetired = { retired = $0 }
        coord.onHistoryDecisionUpdated = { _, _, _, text in summary = text }

        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(generation: coord.currentGeneration)
        _ = coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data(repeating: 1, count: 1_644), pcmByteCount: 8_000)
        for _ in 0..<40 where retired.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }

        #expect(committed == "更新 Base CI 和 Google")
        #expect(proc.lastRequest?.candidates == ["Base CI"])
        let expectedOverlap = VocabularyOverlapCheck(existing: "Base", candidate: "Base CI")
        #expect(proc.lastRequest?.overlappingExisting == [expectedOverlap])
        #expect(retired.map(\.term) == ["Base"] && summary.contains("移出冗余：Base"))
    }

    @Test("SettingsViewModel locks manual hotwords by default and manages lock, rescue, clear, and audit")
    @MainActor
    func settingsViewModelVocabularyControls() {
        let store = AuditVocabStore()
        store.vocab = HotwordVocabulary(
            entries: [HotwordEntry(term: "AutoOne", isLocked: false)],
            retired: [RetiredHotwordEntry(term: "OldNoise", reason: .noise, hitCount: 2)]
        )
        let perms = PermissionsSnapshot(
            microphone: .authorized,
            accessibilityTrusted: true,
            postEventAccess: true,
            hotkeyBackend: .hidTap
        )
        let vm = SettingsViewModel(
            store: store,
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            hotwordStore: store
        )
        vm.addHotword("MyBrand")
        #expect(vm.hotwordEntries.first { $0.term == "MyBrand" }?.isLocked == true)
        vm.toggleHotwordLock("MyBrand")
        #expect(vm.hotwordEntries.first { $0.term == "MyBrand" }?.isLocked == false)
        vm.rescueRetiredHotword("OldNoise")
        #expect(vm.retiredHotwords.isEmpty)
        #expect(vm.hotwordEntries.first { $0.term == "OldNoise" }?.isLocked == true)
        #expect(vm.hotwordEntries.first { $0.term == "OldNoise" }?.hitCount == 2)

        var auditTriggered = 0
        vm.vocabularyAuditor = { auditTriggered += 1 }
        #expect(vm.canRunVocabularyAudit)
        vm.runVocabularyAuditNow()
        #expect(auditTriggered == 1)
        vm.applyVocabularyAuditing(true)
        #expect(!vm.canRunVocabularyAudit)
        vm.runVocabularyAuditNow()
        #expect(auditTriggered == 1)
        vm.applyVocabularyAuditing(false)

        store.vocab.retire("AutoOne", reason: .generic)
        vm.refreshHotwords()
        #expect(vm.retiredHotwords.count == 1)
        vm.removeRetiredHotword("AutoOne")
        #expect(vm.retiredHotwords.isEmpty)
        store.vocab.retire("MyBrand", reason: .generic)
        vm.refreshHotwords()
        vm.clearRetiredHotwords()
        #expect(vm.retiredHotwords.isEmpty)
    }
}
