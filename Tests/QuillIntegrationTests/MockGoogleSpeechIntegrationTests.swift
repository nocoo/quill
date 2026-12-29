import CryptoKit
import Darwin
import Foundation
import QuillCore
import QuillPlatform
import QuillSpeechGoogle
import Testing

private enum MockGoogleServer {
    static func startWebSocket() -> (fd: Int32, port: UInt16)? {
        guard let (serverFD, port) = bindLoopback() else { return nil }
        DispatchQueue(label: "ai.hexly.quill.mockgoogle.ws").async {
            serveWebSocket(serverFD: serverFD)
        }
        return (serverFD, port)
    }

    static func startBatchHTTP(responseJSON: String) -> (fd: Int32, port: UInt16)? {
        guard let (serverFD, port) = bindLoopback() else { return nil }
        DispatchQueue(label: "ai.hexly.quill.mockgoogle.http").async {
            serveHTTP(serverFD: serverFD, responseJSON: responseJSON)
        }
        return (serverFD, port)
    }

    private static func bindLoopback() -> (Int32, UInt16)? {
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(serverFD, 2) == 0 else {
            close(serverFD)
            return nil
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(serverFD, $0, &len) }
        }
        return (serverFD, UInt16(bigEndian: actual.sin_port))
    }

    private static func serveWebSocket(serverFD: Int32) {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var reqBuf = [UInt8](repeating: 0, count: 4_096)
        let received = recv(fd, &reqBuf, reqBuf.count, 0)
        guard received > 0, let req = String(bytes: reqBuf[0..<received], encoding: .utf8) else { return }
        guard let wsKey = headerValue("Sec-WebSocket-Key", in: req),
              headerValue("x-goog-api-key", in: req) == "AIzaLoopbackKey" else { return }
        let acceptVal = computeAccept(wsKey)
        let handshake = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(acceptVal)\r\n\r\n"
        handshake.withCString { _ = send(fd, $0, strlen($0), 0) }

        while let frame = readMaskedTextFrame(fd: fd) {
            if frame.contains(#""setup""#) && frame.contains("VERBATIM") {
                sendTextFrame(fd: fd, text: #"{"setupComplete":{}}"#)
            } else if frame.contains("activityEnd") {
                sendTextFrame(fd: fd, text: #"{"serverContent":{"interimInputTranscription":{"text":"你好"}}}"#)
                sendTextFrame(fd: fd, text: #"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
                sendTextFrame(
                    fd: fd,
                    text: #"{"serverContent":{"inputTranscription":{"text":"你好 Gemini！"},"generationComplete":true}}"#
                )
                break
            }
        }
    }

    private static func serveHTTP(serverFD: Int32, responseJSON: String) {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var reqBuf = [UInt8](repeating: 0, count: 8_192)
        let received = recv(fd, &reqBuf, reqBuf.count, 0)
        guard received > 0, let req = String(bytes: reqBuf[0..<received], encoding: .utf8) else { return }
        let ok = req.contains("POST /v1beta/interactions")
            && headerValue("x-goog-api-key", in: req) == "AIzaLoopbackBatch"
            && headerValue("Api-Revision", in: req) == "2026-05-20"
        let statusLine = ok ? "HTTP/1.1 200 OK" : "HTTP/1.1 400 Bad Request"
        let body = ok ? responseJSON : #"{"error":{"status":"INVALID_ARGUMENT"}}"#
        let response = "\(statusLine)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        response.withCString { _ = send(fd, $0, strlen($0), 0) }
    }

    private static func headerValue(_ name: String, in raw: String) -> String? {
        for line in raw.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2,
               parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func computeAccept(_ key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    private static func readExact(fd: Int32, count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = out.withUnsafeMutableBytes { buf in
                recv(fd, buf.baseAddress?.advanced(by: offset), count - offset, 0)
            }
            if got <= 0 { return nil }
            offset += got
        }
        return out
    }

    private static func readMaskedTextFrame(fd: Int32) -> String? {
        guard let head = readExact(fd: fd, count: 2) else { return nil }
        if (head[0] & 0x0F) == 0x08 { return nil }
        var length = Int(head[1] & 0x7F)
        if length == 126 {
            guard let ext = readExact(fd: fd, count: 2) else { return nil }
            length = (Int(ext[0]) << 8) | Int(ext[1])
        } else if length == 127 {
            guard let ext = readExact(fd: fd, count: 8) else { return nil }
            length = ext.reduce(0) { ($0 << 8) | Int($1) }
        }
        guard let mask = readExact(fd: fd, count: 4),
              var payload = readExact(fd: fd, count: length) else { return nil }
        for idx in 0..<payload.count { payload[idx] ^= mask[idx % 4] }
        return String(bytes: payload, encoding: .utf8)
    }

    private static func sendTextFrame(fd: Int32, text: String) {
        let bytes = Array(text.utf8)
        var frame: [UInt8] = [0x81]
        if bytes.count < 126 {
            frame.append(UInt8(bytes.count))
        } else {
            frame.append(126)
            frame.append(UInt8((bytes.count >> 8) & 0xFF))
            frame.append(UInt8(bytes.count & 0xFF))
        }
        frame.append(contentsOf: bytes)
        frame.withUnsafeBytes { _ = send(fd, $0.baseAddress, $0.count, 0) }
    }
}

@Suite("MockGoogleSpeechIntegration")
struct MockGoogleSpeechIntegrationTests {
    @Test("streams real Google Live WebSocket frames over loopback and returns finalized transcript")
    func endToEndGoogleLiveWebSocket() async throws {
        guard let server = MockGoogleServer.startWebSocket() else {
            Issue.record("Failed to bind mock Google WS server")
            return
        }
        defer { close(server.fd) }

        let baseURL = "http://127.0.0.1:\(server.port)/v1beta"
        let engine = GoogleSpeechEngine(baseURLOverride: baseURL)
        let adapter = EphemeralNetworkAdapter(isTestMode: true)
        let client = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(
                baseURL: baseURL,
                apiKey: "AIzaLoopbackKey",
                vocabulary: ["Gemini", "Quill"],
                drainMaxMs: 2_000
            ),
            transport: adapter
        ))
        try await client.start()
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 9, count: 1_280))
        let result = await client.finish()
        #expect(result == .usable(text: "你好 Gemini！", completeness: .complete))
    }

    @Test("uploads real Google Batch Interactions JSON over loopback and parses transcript")
    func endToEndGoogleBatchHTTP() async {
        let okBody = """
        {"object":"interaction","status":"completed","model":"gemini-transcribe-1",
         "usage":{"total_input_tokens":20,"total_output_tokens":4},
         "steps":[{"type":"model_output","content":[{"type":"text","text":"批量测试成功"}]}]}
        """
        guard let server = MockGoogleServer.startBatchHTTP(responseJSON: okBody) else {
            Issue.record("Failed to bind mock Google HTTP server")
            return
        }
        defer { close(server.fd) }

        let baseURL = "http://127.0.0.1:\(server.port)/v1beta"
        let engine = GoogleSpeechEngine(baseURLOverride: baseURL)
        let adapter = EphemeralNetworkAdapter(isTestMode: true)
        let client = engine.makeBatchClient(
            request: SpeechBatchRequest(baseURL: baseURL, apiKey: "AIzaLoopbackBatch", vocabulary: ["Quill"]),
            transport: adapter,
            diagnostics: nil,
            sessionToken: nil
        )
        let result = await client.transcribe(wavData: Data("RIFF0000WAVE".utf8))
        #expect(result == .usable(text: "批量测试成功", completeness: .complete))
    }
}
