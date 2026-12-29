import Foundation
import QuillCore
import QuillSpeechGoogle

final class GoogleScriptedSession: RealtimeWebSocketSession, @unchecked Sendable {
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
        let list: [CheckedContinuation<String, Error>] = lock.withLock {
            closedNormal = normal
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in list {
            waiter.resume(throwing: TransportError.connectionClosed(code: normal ? 1000 : nil, reason: "closed"))
        }
    }
}

final class GoogleScriptedTransport: RealtimeWebSocketTransport, BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var session: GoogleScriptedSession?
    var sessionsQueue: [GoogleScriptedSession] = []
    var connectError: Error?
    var lastConnectURL: URL?
    var lastConnectHeaders: [String: String] = [:]
    var diagResponse: (Int, Data)?
    var diagCalledURLs: [URL] = []

    var postResponse: (Int, Data) = (200, Data())
    var postError: Error?
    var lastPostURL: URL?
    var lastPostHeaders: [String: String] = [:]
    var lastPostBody: Data?

    func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        try lock.withLock {
            lastConnectURL = url
            lastConnectHeaders = headers
            if let err = connectError { throw err }
            if !sessionsQueue.isEmpty { return sessionsQueue.removeFirst() }
            guard let ws = session else {
                throw TransportError.connectionClosed(code: nil, reason: "no_session")
            }
            return ws
        }
    }

    func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? {
        lock.withLock {
            diagCalledURLs.append(url)
            return diagResponse
        }
    }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        try lock.withLock {
            lastPostURL = url
            lastPostHeaders = headers
            lastPostBody = body
            if let err = postError { throw err }
            return postResponse
        }
    }
}

final class GoogleMemoryCredentialSources: SpeechCredentialSourceAccess, @unchecked Sendable {
    private let lock = NSLock()
    let isTestMode: Bool
    private var env: [String: String]
    private var files: [String: Data]

    init(isTestMode: Bool = false, env: [String: String] = [:], files: [String: Data] = [:]) {
        self.isTestMode = isTestMode
        self.env = env
        self.files = files
    }

    func environmentValue(forKey key: String) -> String? {
        guard !isTestMode else { return nil }
        return lock.withLock { env[key] }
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
        throw ConfigError.lockTimeout
    }

    func removePrivateFileIfPresent(at relativeConfigPath: String) throws {
        throw ConfigError.lockTimeout
    }
}

final class GoogleMetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [RealtimeLatencyMetrics] = []
    private var previews: [RealtimeTranscriptPreview] = []

    func appendMetric(_ item: RealtimeLatencyMetrics) {
        lock.withLock { items.append(item) }
    }

    func appendPreview(_ item: RealtimeTranscriptPreview) {
        lock.withLock { previews.append(item) }
    }

    func allMetrics() -> [RealtimeLatencyMetrics] { lock.withLock { items } }
    func allPreviews() -> [RealtimeTranscriptPreview] { lock.withLock { previews } }
}
