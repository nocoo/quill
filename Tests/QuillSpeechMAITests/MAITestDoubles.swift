import Foundation
import QuillCore
import QuillSpeechMAI

final class MAIScriptedSession: RealtimeWebSocketSession, @unchecked Sendable {
    private let lock = NSLock()
    var sent: [String] = []
    var closedNormal: Bool?
    var sendError: Error?
    private var incoming: [String]
    private var waiters: [CheckedContinuation<String, Error>] = []

    init(incoming: [String] = []) {
        self.incoming = incoming
    }

    func push(_ text: String) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst() }
            incoming.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    func failAll(_ error: Error) {
        let list: [CheckedContinuation<String, Error>] = lock.withLock {
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in list { waiter.resume(throwing: error) }
    }

    func sendText(_ text: String) async throws {
        if let err = lock.withLock({ sendError }) { throw err }
        lock.withLock { sent.append(text) }
    }

    func receiveText() async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let next: Result<String, Error>? = lock.withLock {
                if !incoming.isEmpty { return .success(incoming.removeFirst()) }
                if closedNormal != nil {
                    return .failure(TransportError.connectionClosed(code: nil, reason: "closed"))
                }
                waiters.append(cont)
                return nil
            }
            if let next { cont.resume(with: next) }
        }
    }

    func close(normal: Bool) {
        lock.withLock { closedNormal = normal }
        failAll(TransportError.connectionClosed(code: nil, reason: "closed"))
    }
}

final class MAIScriptedTransport: RealtimeWebSocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var storedSession: MAIScriptedSession?
    private var storedConnectError: Error?
    private var storedDiag: (statusCode: Int, body: Data)?

    var session: MAIScriptedSession? {
        get { lock.withLock { storedSession } }
        set { lock.withLock { storedSession = newValue } }
    }

    var connectError: Error? {
        get { lock.withLock { storedConnectError } }
        set { lock.withLock { storedConnectError = newValue } }
    }

    var diagResponse: (statusCode: Int, body: Data)? {
        get { lock.withLock { storedDiag } }
        set { lock.withLock { storedDiag = newValue } }
    }

    func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        if let err = connectError { throw err }
        guard let session else { throw TransportError.connectionClosed(code: nil, reason: "no session") }
        return session
    }

    func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? {
        diagResponse
    }
}

struct MAIRecordedPost: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

final class MAIScriptedBatchTransport: BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URL, [String: String], Data) throws -> (Int, Data)
    private var recorded: [MAIRecordedPost] = []

    init(_ handler: @escaping @Sendable (URL, [String: String], Data) throws -> (Int, Data)) {
        self.handler = handler
    }

    var requests: [MAIRecordedPost] { lock.withLock { recorded } }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        lock.withLock { recorded.append(MAIRecordedPost(url: url, headers: headers, body: body)) }
        return try handler(url, headers, body)
    }
}

final class MAIMemoryCredentialSources: SpeechCredentialSourceAccess, @unchecked Sendable {
    private let lock = NSLock()
    let isTestMode: Bool
    private var env: [String: String]
    private var files: [String: Data]
    var writeError: Error?

    init(isTestMode: Bool = false, env: [String: String] = [:], files: [String: Data] = [:]) {
        self.isTestMode = isTestMode
        self.env = env
        self.files = files
    }

    func environmentValue(forKey key: String) -> String? {
        guard !isTestMode else { return nil }
        let value = lock.withLock { env[key] }?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    func readPrivateFileUTF8(at relativeConfigPath: String) -> String? {
        guard let data = readPrivateFileData(at: relativeConfigPath) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    func readPrivateFileData(at relativeConfigPath: String) -> Data? {
        guard !isTestMode else { return nil }
        return lock.withLock { files[relativeConfigPath] }
    }

    func writePrivateFileAtomically(_ data: Data, at relativeConfigPath: String) throws {
        if let err = lock.withLock({ writeError }) { throw err }
        if isTestMode { throw ConfigError.lockTimeout }
        lock.withLock { files[relativeConfigPath] = data }
    }

    func removePrivateFileIfPresent(at relativeConfigPath: String) throws {
        if let err = lock.withLock({ writeError }) { throw err }
        if isTestMode { throw ConfigError.lockTimeout }
        lock.withLock { _ = files.removeValue(forKey: relativeConfigPath) }
    }
}

final class MAIMetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [RealtimeLatencyMetrics] = []

    func append(_ item: RealtimeLatencyMetrics) {
        lock.withLock { list.append(item) }
    }

    func first() -> RealtimeLatencyMetrics? {
        lock.withLock { list.first }
    }
}
