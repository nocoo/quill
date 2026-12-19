import Foundation

public struct PrewarmedRealtimeSlot: Sendable {
    public let baseURL: String
    public let apiKey: String
    public let language: String?
    public let session: any RealtimeWebSocketSession
    public let readyAt: Date

    public init(
        baseURL: String,
        apiKey: String,
        language: String?,
        session: any RealtimeWebSocketSession,
        readyAt: Date
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.language = language
        self.session = session
        self.readyAt = readyAt
    }
}

// Single-slot zero-audio warm standby pool that hides Larky's ~1.2s TLS+WS+session.update
// cold handshake while sending zero audio bytes and closing automatically after idleTTL.
public actor LarkyWarmConnectionPool {
    private let transport: any RealtimeWebSocketTransport
    private let isTestMode: Bool
    private let idleTTLSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date

    private var slot: PrewarmedRealtimeSlot?
    private var expiryTask: Task<Void, Never>?
    private var inFlightTask: Task<Void, Never>?
    private var slotGeneration: UInt64 = 0

    public init(
        transport: any RealtimeWebSocketTransport,
        isTestMode: Bool = false,
        idleTTLSeconds: TimeInterval = 40.0,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.isTestMode = isTestMode
        self.idleTTLSeconds = idleTTLSeconds
        self.nowProvider = nowProvider
    }

    public var hasReadySlot: Bool {
        slot != nil
    }

    public func prewarm(config: MaiRealtimeConfig) {
        guard !isTestMode, !config.apiKey.isEmpty else { return }
        if let existing = slot,
           matches(existing, config: config),
           nowProvider().timeIntervalSince(existing.readyAt) < idleTTLSeconds {
            return
        }
        invalidate()
        slotGeneration &+= 1
        let gen = slotGeneration
        let capturedTransport = transport
        inFlightTask = Task {
            guard let endpoints = try? LarkyEndpointResolver.resolve(config.baseURL) else { return }
            guard let ws = try? await capturedTransport.connect(
                url: endpoints.realtimeWebSocketURL,
                headers: ["api-key": config.apiKey],
                timeoutSeconds: config.handshakeTimeoutSeconds
            ) else {
                return
            }
            if Task.isCancelled {
                ws.close(normal: true)
                return
            }
            do {
                try await ws.sendText(MaiRealtimeProtocol.sessionUpdateJSON(language: config.language))
                let ready = try await Self.waitForSessionUpdated(session: ws, timeoutSeconds: 5.0)
                guard ready, !Task.isCancelled else {
                    ws.close(normal: true)
                    return
                }
                self.installSlot(
                    PrewarmedRealtimeSlot(
                        baseURL: config.baseURL,
                        apiKey: config.apiKey,
                        language: config.language,
                        session: ws,
                        readyAt: nowProvider()
                    ),
                    generation: gen
                )
            } catch {
                ws.close(normal: false)
            }
        }
    }

    public func takeReadySession(for config: MaiRealtimeConfig) -> (any RealtimeWebSocketSession)? {
        guard let existing = slot else { return nil }
        guard matches(existing, config: config),
              nowProvider().timeIntervalSince(existing.readyAt) < idleTTLSeconds else {
            invalidate()
            return nil
        }
        slot = nil
        expiryTask?.cancel()
        expiryTask = nil
        return existing.session
    }

    public func invalidate() {
        slotGeneration &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        if let existing = slot {
            slot = nil
            existing.session.close(normal: true)
        }
    }

    private func installSlot(_ newSlot: PrewarmedRealtimeSlot, generation: UInt64) {
        guard generation == slotGeneration else {
            newSlot.session.close(normal: true)
            return
        }
        slot = newSlot
        inFlightTask = nil
        let ttlNs = UInt64(max(0.1, idleTTLSeconds) * 1_000_000_000)
        expiryTask = Task {
            try? await Task.sleep(nanoseconds: ttlNs)
            guard !Task.isCancelled else { return }
            self.expireIfCurrent(generation: generation)
        }
    }

    private func expireIfCurrent(generation: UInt64) {
        guard generation == slotGeneration else { return }
        invalidate()
    }

    private func matches(_ existing: PrewarmedRealtimeSlot, config: MaiRealtimeConfig) -> Bool {
        existing.baseURL == config.baseURL
            && existing.apiKey == config.apiKey
            && existing.language == config.language
    }

    private static func waitForSessionUpdated(
        session: any RealtimeWebSocketSession,
        timeoutSeconds: TimeInterval
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline && !Task.isCancelled {
            let text = try await session.receiveText()
            if text.contains("\"session.updated\"") {
                return true
            }
            if text.contains("\"type\":\"error\"") || text.contains("\"type\": \"error\"") {
                return false
            }
        }
        return false
    }
}
