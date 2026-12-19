import Foundation

extension DictationSessionCoordinator {
    func presentInsertionFeedback(outcome: InsertionOutcome, text: String, partialWarning: Bool) {
        lastTranscript = text
        switch outcome {
        case .insertedAX, .pastedHID:
            lastInsertedText = text
            if partialWarning {
                _ = islandVM.showFeedback(
                    message: "连接超时 · 已保留已确认片段",
                    tone: .warning,
                    geometry: geometryProvider()
                )
            } else {
                _ = islandVM.beginCollapse()
            }
        default:
            let detail = Self.denialFeedback(for: outcome)
            _ = islandVM.showFeedback(
                message: detail.message,
                tone: detail.tone,
                geometry: geometryProvider(),
                copyableText: text
            )
        }
    }

    private static func denialFeedback(for outcome: InsertionOutcome) -> (message: String, tone: FeedbackTone) {
        switch outcome {
        case .deniedNoWrite(.securityBlocked):
            return ("安全输入已锁定 · 未自动写入", .warning)
        case .deniedNoWrite(.targetFocusChanged), .deniedNoWrite(.targetSnapshotDrifted):
            return ("焦点已切换 · 点击复制识别结果", .info)
        case .deniedNoWrite(.commandReplacementUnprovable):
            return ("未能验证原选区 · 可直接复制", .warning)
        case .deniedNoWrite(.permissionMissing):
            return ("缺少辅助功能/发键权限 · 可直接复制", .warning)
        case .deniedNoWrite(.unknownTarget):
            return ("未检测到活跃输入框 · 可直接复制", .warning)
        case .abortedModifiersHeld:
            return ("修饰键未松开 · 可直接复制", .warning)
        case .heldOnClipboardUnverified:
            return ("输入框未确认写入 · 可直接复制", .info)
        default:
            return ("未能自动写入 · 可直接复制", .warning)
        }
    }

    public static func formatRealtimeError(_ raw: String, apiKey: String = "") -> String {
        if raw.contains("ip_not_allowed") {
            return "网关拦截 (403) · 请检查 IP/IPv6 白名单"
        }
        if raw.contains("401") || raw.contains("unauthorized") {
            return "API Key 无效 (401) · 请重新保存"
        }
        if raw.contains("missingAPIKey") || raw.contains("missing_api_key") || raw.contains("Missing") {
            return "未配置 Larky API Key"
        }
        if raw.contains("handshakeTimeout") || raw.contains("Timed out") {
            return "Larky 握手超时 · 请检查网络"
        }
        return "实时识别失败 · \(ErrorSanitizer.redact(raw, apiKey: apiKey).prefix(40))"
    }

    func scheduleHotwordExtraction(
        from text: String,
        proposedTerms: [String],
        needsFastPass: Bool,
        token: UInt64
    ) {
        let config = configProvider()
        guard config.llmEnabled, let postProcessor, let onHotwordsExtracted else { return }
        guard claimToken(&shadowOwnerTokens, token) else { return }
        let existing = vocabularyProvider?() ?? []
        let mappings = vocabularyMappingsProvider?() ?? []
        let statusCB = onHotwordStatus
        Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            var workingText = text
            var terms = proposedTerms
            if needsFastPass {
                let fast = await postProcessor.cleanup(
                    rtText: nil,
                    batchText: text,
                    config: config,
                    vocabulary: existing,
                    mappings: mappings
                )
                guard !Task.isCancelled else { return }
                if !fast.text.isEmpty { workingText = fast.text }
                terms.append(contentsOf: fast.candidateTerms)
            }
            let candidates = MagpieCleanupClient.mergeHotwordCandidates(
                proposed: terms,
                transcript: workingText,
                existing: existing
            )
            guard !candidates.isEmpty else {
                await MainActor.run { statusCB?("上次提取：未发现新候选热词") }
                return
            }
            let extracted = await postProcessor.extractHotwords(
                from: workingText,
                candidates: candidates,
                config: config
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !extracted.isEmpty {
                    onHotwordsExtracted(extracted)
                }
                let detail = extracted.isEmpty ? "Decision 未保留" : extracted.joined(separator: ", ")
                statusCB?("上次提取：候选 \(candidates.count) → 保留 \(extracted.count)（\(detail)）")
            }
        }
    }

    func tryDispatchTriggerWord(text: String) -> Bool {
        guard let executor = triggerCommandExecutor,
              let match = TriggerWordMatcher.match(transcript: text, rules: configProvider().triggerWords) else {
            return false
        }
        lastTranscript = match.payload
        resetActiveSessionState()
        let phrase = match.rule.phrase
        _ = islandVM.showFeedback(
            message: "已触发「\(phrase)」· 发送中",
            tone: .info,
            geometry: geometryProvider(),
            copyableText: match.payload
        )
        let onCompleted = onTriggerCompleted
        Task { @MainActor [weak self] in
            let result = await executor.execute(rule: match.rule, payload: match.payload)
            guard let self else { return }
            if result.succeeded {
                _ = self.islandVM.showFeedback(
                    message: "已发送至「\(phrase)」",
                    tone: .info,
                    geometry: self.geometryProvider(),
                    copyableText: match.payload
                )
            } else {
                let reason = result.detail.isEmpty ? "执行失败" : result.detail
                _ = self.islandVM.showFeedback(
                    message: "触发「\(phrase)」失败 · \(reason)",
                    tone: .error,
                    geometry: self.geometryProvider(),
                    copyableText: match.payload
                )
            }
            onCompleted?()
        }
        return true
    }
}
