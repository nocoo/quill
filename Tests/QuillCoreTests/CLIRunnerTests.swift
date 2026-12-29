import Foundation
import QuillCore
import Testing

final class InMemoryConfigStore: QuillConfigStoreProviding, @unchecked Sendable {
    var config = QuillConfig()
    var healthy = true
    var shouldThrowOnLoad: Error?
    var shouldThrowOnUpdate: Error?

    func loadConfig() throws -> QuillConfig {
        if let err = shouldThrowOnLoad { throw err }
        return config
    }

    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        if let err = shouldThrowOnUpdate { throw err }
        var next = config
        try transform(&next)
        try next.validate()
        config = next
        return next
    }

    func isConfigDirectoryHealthy() -> Bool { healthy }
}

@Suite("CLIRunner")
struct CLIRunnerTests {
    private static let authorizedPerms = PermissionsSnapshot(
        microphone: .authorized,
        accessibilityTrusted: true,
        postEventAccess: true,
        hotkeyBackend: .hidTap,
        attribution: .cliHostTerminal
    )

    private static let sampleProbeFailureEvent = SpeechDiagnosticEvent(
        provider: SpeechProviderID(staticValidated: "google"),
        stage: .probe,
        severity: .error,
        kind: .probeFailed,
        reason: .rateLimited,
        latencyMs: 88,
        httpStatus: 429,
        wsCloseCode: 1008,
        failureKind: .quotaOrRateLimited
    )
    @Test("handles version, skill, help, config, and doctor commands")
    func happyPathsAndErrors() {
        let store = InMemoryConfigStore()
        let runner = CLIRunner(
            configStore: store,
            permissionsProvider: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap,
                    attribution: .cliHostTerminal
                )
            },
            isTestMode: true
        )

        #expect(runner.run(arguments: ["--version"]).stdout == "\(QuillVersion.current)\n")
        let skillOut = runner.run(arguments: ["--skill"]).stdout
        #expect(skillOut.contains("quill doctor"))
        #expect(!skillOut.contains("quill demo"))
        #expect(runner.run(arguments: ["--help"]).exitCode == .ok)
        #expect(runner.run(arguments: []).exitCode == .usageError)
        #expect(runner.run(arguments: ["unknown"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["demo"]).exitCode == .usageError)

        #expect(runner.run(arguments: ["config", "show"]).exitCode == .ok)
        #expect(runner.run(arguments: ["config", "show", "--json"]).exitCode == .ok)
        let setRes = runner.run(arguments: ["config", "set", "historyLimit", "12", "--json"])
        #expect(setRes.exitCode == .ok && store.config.historyLimit == 12)
        #expect(runner.run(arguments: ["config", "set", "historyLimit", "bad"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config", "set", "onlyOne"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config", "nope"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config"]).exitCode == .usageError)

        let docRes = runner.run(arguments: ["doctor", "--strict", "--json"])
        #expect(docRes.exitCode == .ok && docRes.stdout.contains("host-terminal"))
        #expect(runner.run(arguments: ["doctor"]).stdout.contains("host-terminal"))
    }

    @Test("handles IO failures and doctor --strict exit code 5")
    func errorBranches() {
        let store = InMemoryConfigStore()
        let runner = CLIRunner(
            configStore: store,
            permissionsProvider: {
                PermissionsSnapshot(
                    microphone: .denied,
                    accessibilityTrusted: false,
                    postEventAccess: false,
                    hotkeyBackend: .unavailable,
                    attribution: .cliHostTerminal
                )
            },
            isTestMode: true
        )

        #expect(runner.run(arguments: ["doctor", "--strict", "--json"]).exitCode == .permissionMissing)
        store.shouldThrowOnLoad = ConfigError.lockTimeout
        #expect(runner.run(arguments: ["config", "show", "--json"]).exitCode == .ioOrAudioError)
        store.shouldThrowOnUpdate = ConfigError.lockTimeout
        #expect(runner.run(arguments: ["config", "set", "historyLimit", "10"]).exitCode == .ioOrAudioError)
    }

    @Test("handles speechProvider allowlist and quill logs in test and live modes")
    func logsAndProviderAllowlist() {
        let store = InMemoryConfigStore()
        let googleID = SpeechProviderID(staticValidated: "google")
        let perms = Self.authorizedPerms
        let sampleEvent = Self.sampleProbeFailureEvent
        let liveRunner = CLIRunner(
            configStore: store,
            permissionsProvider: { perms },
            allowedProviders: [.mai, googleID],
            logsHandler: { limit in
                SpeechDiagnosticsSnapshot(events: Array([sampleEvent].prefix(limit)), droppedWriteCount: 2)
            },
            isTestMode: false
        )
        #expect(liveRunner.run(arguments: ["config", "set", "speechProvider", "google"]).exitCode == .ok)
        #expect(store.config.speechProvider == googleID)
        #expect(liveRunner.run(arguments: ["config", "set", "speechProvider", "unknown"]).exitCode == .usageError)

        let jsonLogs = liveRunner.run(arguments: ["logs", "--tail", "10", "--json"])
        #expect(jsonLogs.exitCode == .ok)
        #expect(jsonLogs.stdout.contains("\"droppedWriteCount\":2"))
        #expect(jsonLogs.stdout.contains("probeFailed"))

        let plainLogs = liveRunner.run(arguments: ["logs", "--tail", "5"])
        #expect(plainLogs.exitCode == .ok && plainLogs.stdout.contains("google/probe"))
        #expect(plainLogs.stdout.contains("latencyMs=88") && plainLogs.stdout.contains("http=429"))

        #expect(liveRunner.run(arguments: ["logs", "--tail", "0"]).exitCode == .usageError)
        #expect(liveRunner.run(arguments: ["logs", "--tail", "501"]).exitCode == .usageError)
        #expect(liveRunner.run(arguments: ["logs", "--tail", "abc"]).exitCode == .usageError)
        #expect(liveRunner.run(arguments: ["logs", "--bogus"]).exitCode == .usageError)

        let testRunner = CLIRunner(
            configStore: store,
            permissionsProvider: { perms },
            logsHandler: { _ in SpeechDiagnosticsSnapshot(events: [sampleEvent], droppedWriteCount: 9) },
            isTestMode: true
        )
        let emptyJSON = testRunner.run(arguments: ["logs", "--json"])
        #expect(emptyJSON.exitCode == .ok && emptyJSON.stdout.contains("\"events\":[]"))
        let emptyPlain = testRunner.run(arguments: ["logs"])
        #expect(emptyPlain.exitCode == .ok && emptyPlain.stdout.contains("No speech diagnostic events"))
    }

    @Test("probe command handles missing handler, ok output, and failure output in plain and json")
    func probeCommandVariants() {
        let store = InMemoryConfigStore()
        let noHandler = CLIRunner(configStore: store) { Self.authorizedPerms }
        #expect(noHandler.run(arguments: ["probe", "--json"]).exitCode == .configOrAuthError)

        let okRunner = CLIRunner(
            configStore: store,
            permissionsProvider: { Self.authorizedPerms },
            probeHandler: { _ in
                SpeechProbeReport(
                    provider: .mai,
                    gatewayOrigin: "https://larky.hexly.ai",
                    keySource: "file",
                    maskedKey: "lky_****1234",
                    realtime: ProbeCheckResult(status: "ok", latencyMs: 42),
                    exitCodeValue: CLIExitCode.ok.rawValue
                )
            }
        )
        let okPlain = okRunner.run(arguments: ["probe"])
        #expect(okPlain.exitCode == .ok && okPlain.stdout.contains("42ms"))
        let okJSON = okRunner.run(arguments: ["probe", "--json"])
        #expect(okJSON.exitCode == .ok && okJSON.stdout.contains("\"ok\":true"))

        let failRunner = CLIRunner(
            configStore: store,
            permissionsProvider: { Self.authorizedPerms },
            probeHandler: { _ in
                SpeechProbeReport(
                    provider: .mai,
                    gatewayOrigin: "https://larky.hexly.ai",
                    keySource: "unset",
                    maskedKey: "unset",
                    realtime: ProbeCheckResult(status: "error", errorCode: "missing_api_key", message: "missing"),
                    failureKind: .missingCredentials,
                    userGuidance: "请填写密钥",
                    exitCodeValue: CLIExitCode.configOrAuthError.rawValue
                )
            }
        )
        let failPlain = failRunner.run(arguments: ["probe"])
        #expect(failPlain.exitCode == .configOrAuthError && failPlain.stdout.contains("rt=error"))
        let failJSON = failRunner.run(arguments: ["probe", "--json"])
        #expect(failJSON.exitCode == .configOrAuthError && failJSON.stdout.contains("\"ok\":false"))
    }
}
