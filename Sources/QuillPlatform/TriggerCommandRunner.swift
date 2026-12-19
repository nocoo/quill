import Darwin
import Foundation
import QuillCore

public struct TriggerCommandRunner: TriggerCommandExecuting, Sendable {
    private static let standardErrorLimit = 8 * 1_024
    private static let standardOutputLimit = 4 * 1_024
    private static let killGraceSeconds: TimeInterval = 1.5
    private static let defaultSearchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin"
    ]
    private static let queue = DispatchQueue(
        label: "com.nocoo.quill.trigger-runner",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public init() {}

    public func execute(rule: TriggerWordRule, payload: String) async -> TriggerCommandResult {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                continuation.resume(returning: Self.executeSync(rule: rule, payload: payload))
            }
        }
    }

    public static func resolveExecutable(
        _ raw: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0"), !trimmed.contains("\n") else { return nil }
        let fm = FileManager.default
        if trimmed.contains("/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return isRunnableFile(at: expanded, fm: fm) ? URL(fileURLWithPath: expanded) : nil
        }
        guard !trimmed.contains(where: \.isWhitespace), trimmed != ".", trimmed != ".." else { return nil }
        for dir in mergedSearchPaths(from: environment["PATH"]) {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(trimmed).path
            if isRunnableFile(at: candidate, fm: fm) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    static func sanitizedEnvironment(
        from base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        env.removeValue(forKey: "LARKY_API_KEY")
        env["QUILL"] = "1"
        env["PATH"] = mergedSearchPaths(from: base["PATH"]).joined(separator: ":")
        return env
    }

    private static func executeSync(rule: TriggerWordRule, payload: String) -> TriggerCommandResult {
        guard (try? rule.validate()) != nil else {
            return TriggerCommandResult(succeeded: false, detail: "触发规则配置无效", launchFailed: true)
        }
        guard let executableURL = resolveExecutable(rule.executable) else {
            return TriggerCommandResult(
                succeeded: false,
                detail: "找不到可执行文件：\(rule.executable)",
                launchFailed: true
            )
        }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = TriggerArgumentBuilder.buildArguments(rule: rule, payload: payload)
        process.environment = sanitizedEnvironment()
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        let output = StreamCapture.make(prefix: "quill-trig-out")
        let errors = StreamCapture.make(prefix: "quill-trig-err")
        let input = rule.stdinMode == .transcript ? StreamCapture.makeInput(text: payload) : nil
        process.standardInput = input?.handle ?? FileHandle.nullDevice
        process.standardOutput = output?.handle ?? FileHandle.nullDevice
        process.standardError = errors?.handle ?? FileHandle.nullDevice
        defer {
            input?.remove()
            output?.remove()
            errors?.remove()
        }
        return launchAndWait(process: process, timeoutMs: rule.timeoutMs, output: output, errors: errors)
    }

    private static func launchAndWait(
        process: Process,
        timeoutMs: Int,
        output: StreamCapture?,
        errors: StreamCapture?
    ) -> TriggerCommandResult {
        let state = ProcessTimeoutState()
        let exit = ProcessExit()
        process.terminationHandler = { _ in exit.signal() }
        do {
            try process.run()
        } catch {
            return TriggerCommandResult(
                succeeded: false,
                detail: ErrorSanitizer.redact(error.localizedDescription),
                launchFailed: true
            )
        }
        let timeoutWork = scheduleTimeout(process: process, state: state, timeoutMs: timeoutMs)
        exit.wait()
        timeoutWork.cancel()

        let status = process.terminationStatus
        let errTail = errors?.readSuffix(limit: standardErrorLimit) ?? ""
        let outTail = output?.readSuffix(limit: standardOutputLimit) ?? ""
        if state.didTimeOut {
            return TriggerCommandResult(
                succeeded: false,
                exitCode: status,
                detail: "执行超时（\(timeoutMs) ms）",
                timedOut: true
            )
        }
        let ok = status == 0 && process.terminationReason == .exit
        let detail = ok ? outTail : (errTail.isEmpty ? (outTail.isEmpty ? "退出码 \(status)" : outTail) : errTail)
        return TriggerCommandResult(
            succeeded: ok,
            exitCode: status,
            detail: ErrorSanitizer.redact(String(detail.prefix(160)))
        )
    }

    private static func scheduleTimeout(
        process: Process,
        state: ProcessTimeoutState,
        timeoutMs: Int
    ) -> DispatchWorkItem {
        let work = DispatchWorkItem {
            guard process.isRunning else { return }
            state.markTimedOut()
            process.terminate()
            let pid = process.processIdentifier
            Self.queue.asyncAfter(deadline: .now() + killGraceSeconds) {
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: work)
        return work
    }

    private static func mergedSearchPaths(from rawPath: String?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let inherited = (rawPath ?? "").split(separator: ":").map(String.init)
        for entry in inherited + defaultSearchPaths where !entry.isEmpty && seen.insert(entry).inserted {
            result.append(entry)
        }
        return result
    }

    private static func isRunnableFile(at path: String, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue && fm.isExecutableFile(atPath: path)
    }
}

private final class ProcessExit: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    func signal() {
        semaphore.signal()
    }

    func wait() {
        semaphore.wait()
        semaphore.signal()
    }
}

private final class ProcessTimeoutState: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    var didTimeOut: Bool {
        lock.withLock { timedOut }
    }

    func markTimedOut() {
        lock.withLock { timedOut = true }
    }
}

private final class StreamCapture: @unchecked Sendable {
    let url: URL
    let handle: FileHandle

    private init(url: URL, handle: FileHandle) {
        self.url = url
        self.handle = handle
    }

    func readSuffix(limit: Int) -> String? {
        try? handle.synchronize()
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(limit) ? end - UInt64(limit) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        let body = start > 0 ? data.drop { $0 & 0xC0 == 0x80 } : data[...]
        let text = (String(bytes: body, encoding: .utf8) ?? String(bytes: body, encoding: .isoLatin1))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    func remove() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    static func make(prefix: String) -> StreamCapture? {
        let template = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix).XXXXXX").path
        var bytes = Array(template.utf8CString)
        let fd = bytes.withUnsafeMutableBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return mkstemp(base)
        }
        guard fd >= 0 else { return nil }
        let rawBytes = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let path = String(bytes: rawBytes, encoding: .utf8) ?? ""
        return StreamCapture(
            url: URL(fileURLWithPath: path),
            handle: FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        )
    }

    static func makeInput(text: String) -> StreamCapture? {
        guard let capture = make(prefix: "quill-trig-in") else { return nil }
        do {
            try capture.handle.write(contentsOf: Data(text.utf8))
            try capture.handle.seek(toOffset: 0)
            return capture
        } catch {
            capture.remove()
            return nil
        }
    }
}
