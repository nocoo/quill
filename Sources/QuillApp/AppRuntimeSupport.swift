import Darwin
import Foundation
import QuillCore
import QuillPlatform

struct MagpieReachabilityCache {
    let url: String
    let reachable: Bool
    let checkedAt: TimeInterval
}

private struct FileStatFingerprint: Equatable {
    let exists: Bool
    let inode: UInt64
    let mtimeSec: Int
    let mtimeNsec: Int
    let size: Int64

    static func capture(path: String) -> FileStatFingerprint {
        var info = stat()
        guard stat(path, &info) == 0 else {
            return FileStatFingerprint(exists: false, inode: 0, mtimeSec: 0, mtimeNsec: 0, size: 0)
        }
        return FileStatFingerprint(
            exists: true,
            inode: info.st_ino,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec,
            size: info.st_size
        )
    }
}

final class ConfigDirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.hexly.quill.config.watch", qos: .utility)
    private let ioQueue = DispatchQueue(label: "ai.hexly.quill.config.io", qos: .utility)
    private let directoryPath: String
    private let configPath: String
    private let vocabularyPath: String
    private let store: FileLockAndAtomicStore
    private let snapshotCache: AppSnapshotCache
    private let onChanged: @MainActor (Bool) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pendingItem: DispatchWorkItem?
    private var retryItem: DispatchWorkItem?
    private var consecutiveReadFailures = 0
    private var lastConfigFP: FileStatFingerprint?
    private var lastVocabFP: FileStatFingerprint?
    private var stopped = false

    init?(
        directoryPath: String,
        store: FileLockAndAtomicStore,
        snapshotCache: AppSnapshotCache,
        onChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.directoryPath = directoryPath
        self.configPath = store.paths.configFile.path
        self.vocabularyPath = store.paths.vocabularyFile.path
        self.store = store
        self.snapshotCache = snapshotCache
        self.onChanged = onChanged
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.source == nil else { return }
            self.lastConfigFP = nil
            self.lastVocabFP = nil
            let fd = open(self.directoryPath, O_EVTONLY)
            guard fd >= 0 else { return }
            let fsSource = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename],
                queue: self.queue
            )
            fsSource.setEventHandler { [weak self] in
                self?.scheduleReloadLocked()
            }
            fsSource.setCancelHandler {
                close(fd)
            }
            self.source = fsSource
            fsSource.resume()
            // Perform one verified reload after watcher registration so edits before start() are never missed.
            self.reloadChangedFiles(loadConfig: true, loadVocab: true)
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            pendingItem?.cancel()
            pendingItem = nil
            retryItem?.cancel()
            retryItem = nil
            source?.cancel()
            source = nil
        }
    }

    private func scheduleReloadLocked(delayMs: Int = 50) {
        guard !stopped else { return }
        pendingItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.pendingItem = nil
            let curCfgFP = FileStatFingerprint.capture(path: self.configPath)
            let curVocabFP = FileStatFingerprint.capture(path: self.vocabularyPath)
            let shouldLoadConfig = curCfgFP != self.lastConfigFP
            let shouldLoadVocab = curVocabFP != self.lastVocabFP
            guard shouldLoadConfig || shouldLoadVocab else { return }
            self.reloadChangedFiles(
                loadConfig: shouldLoadConfig,
                loadVocab: shouldLoadVocab
            )
        }
        pendingItem = item
        queue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
    }

    private func reloadChangedFiles(loadConfig: Bool, loadVocab: Bool) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            var cfgResult: (QuillConfig, FileStatFingerprint)?
            var vocabResult: (HotwordVocabulary, FileStatFingerprint)?
            var needsRetry = false
            if loadConfig {
                let preFP = FileStatFingerprint.capture(path: self.configPath)
                if let cfg = try? self.store.loadConfig() {
                    let postFP = FileStatFingerprint.capture(path: self.configPath)
                    if preFP == postFP {
                        cfgResult = (cfg, postFP)
                    } else {
                        needsRetry = true
                    }
                } else {
                    needsRetry = true
                }
            }
            if loadVocab {
                let preFP = FileStatFingerprint.capture(path: self.vocabularyPath)
                if let vocab = try? self.store.loadVocabulary() {
                    let postFP = FileStatFingerprint.capture(path: self.vocabularyPath)
                    if preFP == postFP {
                        vocabResult = (vocab, postFP)
                    } else {
                        needsRetry = true
                    }
                } else {
                    needsRetry = true
                }
            }
            let finalCfg = cfgResult
            let finalVocab = vocabResult
            let finalNeedsRetry = needsRetry
            self.queue.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.applyReloadResultsLocked(
                    cfgResult: finalCfg,
                    vocabResult: finalVocab,
                    anyFailure: finalNeedsRetry
                )
            }
        }
    }

    private func applyReloadResultsLocked(
        cfgResult: (QuillConfig, FileStatFingerprint)?,
        vocabResult: (HotwordVocabulary, FileStatFingerprint)?,
        anyFailure: Bool
    ) {
        var configChanged = false
        var vocabChanged = false
        if let (nextCfg, fp) = cfgResult {
            self.lastConfigFP = fp
            if nextCfg != self.snapshotCache.config() {
                self.snapshotCache.setConfig(nextCfg)
                configChanged = true
            }
        }
        if let (nextVocab, fp) = vocabResult {
            self.lastVocabFP = fp
            if nextVocab != self.snapshotCache.vocabulary() {
                self.snapshotCache.setVocabulary(nextVocab)
                vocabChanged = true
            }
        }
        if anyFailure {
            if self.consecutiveReadFailures < 3 {
                self.consecutiveReadFailures += 1
                self.retryItem?.cancel()
                let retry = DispatchWorkItem { [weak self] in
                    self?.scheduleReloadLocked(delayMs: 0)
                }
                self.retryItem = retry
                self.queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: retry)
            }
        } else {
            self.consecutiveReadFailures = 0
        }
        if configChanged || vocabChanged {
            let callback = self.onChanged
            let cfgChanged = configChanged
            Task { @MainActor in callback(cfgChanged) }
        }
    }
}

final class AppSnapshotCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storedConfig = QuillConfig()
    private var storedVocabulary = HotwordVocabulary()

    func config() -> QuillConfig {
        lock.withLock { storedConfig }
    }

    func setConfig(_ config: QuillConfig) {
        lock.withLock { storedConfig = config }
    }

    func vocabulary() -> HotwordVocabulary {
        lock.withLock { storedVocabulary }
    }

    func setVocabulary(_ vocabulary: HotwordVocabulary) {
        lock.withLock { storedVocabulary = vocabulary }
    }
}

extension AppDelegate {
    static func needsWAVRecording(for cfg: QuillConfig) -> Bool {
        cfg.engineMode == .batchOnly || cfg.engineMode == .hybrid
            || cfg.historyLimit > 0 || (cfg.llmEnabled && cfg.decisionRoute == .googleNative)
    }

    static func wavByteCap(for cfg: QuillConfig) -> Int {
        let needsFullWAV = cfg.engineMode == .batchOnly || cfg.engineMode == .hybrid || cfg.historyLimit > 0
        if needsFullWAV { return PCMBufferAccumulator.maxPCMByteCount }
        return max(0, MagpieCleanupClient.maxDecisionAudioBytes - PCMBufferAccumulator.wavHeaderSize)
    }

    func syncPermissionPollTimer(snapshot: PermissionsSnapshot? = nil) {
        let snap = snapshot ?? permissionsAdapter.snapshot()
        let isSettingsVisible = settingsWindow != nil
        let needsPoll = (isSettingsVisible && !snap.isFullyReady && !snap.needsRestartForInsertion)
            || !snap.canInterceptGlobalHotkey
        if !needsPoll {
            stopPermissionPollTimer()
            return
        }
        let targetInterval: Double = isSettingsVisible ? 1.0 : 30.0
        if permissionPollTimer != nil && permissionPollIntervalSeconds == targetInterval {
            return
        }
        stopPermissionPollTimer()
        permissionPollIntervalSeconds = targetInterval
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let leeway: DispatchTimeInterval = isSettingsVisible ? .milliseconds(100) : .seconds(3)
        timer.schedule(deadline: .now() + targetInterval, repeating: targetInterval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshPermissionsAndReattach() }
        }
        permissionPollTimer = timer
        timer.resume()
    }

    func stopPermissionPollTimer() {
        permissionPollTimer?.cancel()
        permissionPollTimer = nil
        permissionPollIntervalSeconds = 0
    }

    func reconcileRecordingsIfNeeded() {
        guard !paths.isTestMode else { return }
        let store = self.store
        Task.detached(priority: .utility) {
            try? store.reconcileRecordings()
        }
    }
}
