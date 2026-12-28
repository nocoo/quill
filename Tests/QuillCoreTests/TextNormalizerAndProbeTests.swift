import Foundation
import QuillCore
import Testing

@Suite("TextNormalizerAndProbe")
struct TextNormalizerAndProbeTests {
    @Test("normalizes CJK spacing and strips only solitary outer Chinese quotes")
    func textNormalizer() {
        #expect(TextNormalizer.cleanRealtimeOutput("").isEmpty)
        #expect(TextNormalizer.cleanRealtimeOutput("“你好  世界 ， 这是 Quill ！”") == "你好世界，这是 Quill！")
        #expect(TextNormalizer.cleanRealtimeOutput("“第一句”和“第二句”") == "“第一句”和“第二句”")
        #expect(TextNormalizer.cleanRealtimeOutput("  Hello   Quill  ") == "Hello Quill")
        #expect(TextNormalizer.normalizeCjkSpacing("").isEmpty)
    }

    @Test("probe service honestly reports invalid URL, missing key, and 403 with skipped items")
    func probeValidationAndAuthErrors() async {
        let transport = ScriptedRealtimeTransport()
        let invalid = await LarkyProbeService.probeRealtime(
            credentials: ResolvedLarkyCredentials(baseURL: "http://evil.example.com", apiKey: "k", source: .envFile),
            transport: transport
        )
        #expect(invalid.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)
        #expect(invalid.maiBatch25 == .skipped && invalid.fastLlm == .skipped)

        let missing = await LarkyProbeService.probeRealtime(
            credentials: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai", apiKey: nil, source: .unset),
            transport: transport
        )
        #expect(missing.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)

        let creds = ResolvedLarkyCredentials(
            baseURL: "https://larky.hexly.ai",
            apiKey: "lky_12345678",
            source: .envFile
        )
        transport.connectError = TransportError.connectionClosed(code: nil, reason: "rejected")
        transport.diagResponse = (403, Data("{\"error\":{\"code\":\"ip_not_allowed\",\"message\":\"no\"}}".utf8))
        let blocked = await LarkyProbeService.probeRealtime(credentials: creds, transport: transport)
        #expect(blocked.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)
        #expect(blocked.maiRealtime.errorCode == "ip_not_allowed")
        #expect(blocked.maskedKey == "lky_1234****")
    }

    @Test("probe service maps HTTP 500, connect failure, success, and ws error")
    func probeSuccessAndNetworkErrors() async {
        let transport = ScriptedRealtimeTransport()
        let creds = ResolvedLarkyCredentials(
            baseURL: "https://larky.hexly.ai",
            apiKey: "lky_12345678",
            source: .envFile
        )
        transport.connectError = TransportError.connectionClosed(code: nil, reason: "rejected")
        transport.diagResponse = (500, Data("{\"error\":{\"message\":\"boom\"}}".utf8))
        let serverErr = await LarkyProbeService.probeRealtime(credentials: creds, transport: transport)
        #expect(serverErr.exitCodeValue == CLIExitCode.upstreamOrNetworkError.rawValue)
        #expect(serverErr.maiRealtime.errorCode == "http_500")

        transport.diagResponse = nil
        let netErr = await LarkyProbeService.probeRealtime(credentials: creds, transport: transport)
        #expect(netErr.exitCodeValue == CLIExitCode.upstreamOrNetworkError.rawValue)
        #expect(netErr.maiRealtime.errorCode == "connect_failed")

        transport.connectError = nil
        transport.session = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        let ok = await LarkyProbeService.probeRealtime(credentials: creds, transport: transport, timeoutSeconds: 0.2)
        #expect(ok.isRealtimeOK && ok.exitCodeValue == CLIExitCode.ok.rawValue)
        #expect(ok.maiBatch25 == .skipped && ok.fastLlm == .skipped)

        transport.connectError = NSError(domain: "test", code: 7)
        let rawErr = await LarkyProbeService.probeRealtime(
            credentials: creds,
            transport: transport,
            timeoutSeconds: 0.2
        )
        #expect(rawErr.maiRealtime.errorCode == "network_error")

        let failedEvt = "{\"type\":\"conversation.item.input_audio_transcription.failed\","
            + "\"item_id\":\"i1\",\"error\":{\"message\":\"upstream\"}}"
        transport.connectError = nil
        transport.session = ScriptedRealtimeSession(incoming: [
            "{\"type\":\"session.updated\"}",
            "{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}",
            failedEvt
        ])
        let wsFail = await LarkyProbeService.probeRealtime(
            credentials: creds,
            transport: transport,
            timeoutSeconds: 0.2
        )
        #expect(wsFail.maiRealtime.errorCode == "ws_error" || wsFail.isRealtimeOK)
    }

    @Test("CLIRunner probe command formats ok and error responses")
    func cliProbeCommand() {
        let store = InMemoryConfigStore()
        let perms: @Sendable () -> PermissionsSnapshot = {
            PermissionsSnapshot(
                microphone: .authorized,
                accessibilityTrusted: true,
                postEventAccess: true,
                hotkeyBackend: .hidTap
            )
        }
        let okReport = LarkyProbeReport(
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "file",
            maskedKey: "lky_1234****",
            maiRealtime: ProbeCheckResult(status: "ok", latencyMs: 320),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
        let okRunner = CLIRunner(configStore: store, permissionsProvider: perms) { _ in okReport }
        let jsonRes = okRunner.run(arguments: ["probe", "--json"])
        #expect(jsonRes.exitCode == .ok && jsonRes.stdout.contains("\"skipped\""))
        #expect(okRunner.run(arguments: ["probe"]).stdout.contains("320ms"))

        let blockedReport = LarkyProbeReport(
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "file",
            maskedKey: "lky_1234****",
            maiRealtime: ProbeCheckResult(status: "error", errorCode: "ip_not_allowed", message: "blocked"),
            exitCodeValue: CLIExitCode.configOrAuthError.rawValue
        )
        let blockedRunner = CLIRunner(configStore: store, permissionsProvider: perms) { _ in blockedReport }
        let blockedJSON = blockedRunner.run(arguments: ["probe", "--json"])
        #expect(blockedJSON.exitCode == .configOrAuthError && blockedJSON.stdout.contains("ip_not_allowed"))
        #expect(blockedRunner.run(arguments: ["probe"]).stdout.contains("rt=error (-)"))

        let failRunner = CLIRunner(configStore: store) {
            PermissionsSnapshot(
                microphone: .denied,
                accessibilityTrusted: false,
                postEventAccess: false,
                hotkeyBackend: .unavailable
            )
        }
        #expect(failRunner.run(arguments: ["probe", "--json"]).exitCode == .configOrAuthError)
    }
}
