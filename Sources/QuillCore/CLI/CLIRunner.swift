import Foundation

private struct JSONErrorBody: Encodable {
    let code: String
    let message: String
}

private struct JSONEnvelope<DataPayload: Encodable>: Encodable {
    let ok: Bool
    let command: String
    let data: DataPayload?
    let error: JSONErrorBody?
}

private struct DemoPayload: Encodable {
    let steps: [String]
    let finalText: String
    let networkCalls: Int
}

private struct DoctorPayload: Encodable {
    let version: String
    let tccSubject: String
    let configDirHealthy: Bool
    let microphone: String
    let accessibilityTrusted: Bool
    let postEventAccess: Bool
    let hotkeyBackend: String
    let testMode: Bool
}

public struct CLIRunner: Sendable {
    private let configStore: any QuillConfigStoreProviding
    private let permissionsProvider: @Sendable () -> PermissionsSnapshot
    private let probeHandler: (@Sendable (QuillConfig) -> LarkyProbeReport)?
    private let isTestMode: Bool

    public init(
        configStore: any QuillConfigStoreProviding,
        permissionsProvider: @escaping @Sendable () -> PermissionsSnapshot,
        probeHandler: (@Sendable (QuillConfig) -> LarkyProbeReport)? = nil,
        isTestMode: Bool = false
    ) {
        self.configStore = configStore
        self.permissionsProvider = permissionsProvider
        self.probeHandler = probeHandler
        self.isTestMode = isTestMode
    }

    public func run(arguments: [String]) -> CLIExecutionResult {
        let parsed = CLICommandSpec.stripGlobalFlags(arguments)
        guard let first = parsed.args.first else {
            let usage = CLICommandSpec.summaryLines.joined(separator: "\n")
            return usageError(command: "help", message: usage, json: parsed.json)
        }
        switch first {
        case "--version", "-v":
            return CLIExecutionResult(exitCode: .ok, stdout: "\(QuillVersion.current)\n")
        case "--skill":
            return CLIExecutionResult(exitCode: .ok, stdout: "\(EmbeddedSkillManual.text)\n")
        case "--help", "-h":
            return CLIExecutionResult(exitCode: .ok, stdout: CLICommandSpec.summaryLines.joined(separator: "\n") + "\n")
        case "demo":
            return runDemo(json: parsed.json)
        case "config":
            return runConfig(args: Array(parsed.args.dropFirst()), json: parsed.json)
        case "doctor":
            return runDoctor(strict: parsed.strict, json: parsed.json)
        case "probe":
            return runProbe(json: parsed.json)
        default:
            return usageError(command: first, message: "Unknown command: \(first)", json: parsed.json)
        }
    }

    private func runProbe(json: Bool) -> CLIExecutionResult {
        guard let probeHandler else {
            return errorResult(
                command: "probe",
                exitCode: .configOrAuthError,
                code: "CONFIG_ERROR",
                message: "Probe handler not configured",
                json: json
            )
        }
        let config = (try? configStore.loadConfig()) ?? QuillConfig()
        let report = probeHandler(config)
        let exitCode = CLIExitCode(rawValue: report.exitCodeValue) ?? .upstreamOrNetworkError
        if json {
            let errorBody = exitCode == .ok ? nil : JSONErrorBody(
                code: report.maiRealtime.errorCode ?? "PROBE_ERROR",
                message: report.maiRealtime.message ?? "Probe failed"
            )
            let env = JSONEnvelope(ok: exitCode == .ok, command: "probe", data: report, error: errorBody)
            return CLIExecutionResult(exitCode: exitCode, stdout: encode(env, with: makeEncoder()) + "\n")
        }
        let status = report.maiRealtime.status
        let latency = report.maiRealtime.latencyMs.map { "\($0)ms" } ?? "-"
        let line = "probe: origin=\(report.gatewayOrigin) key=\(report.maskedKey) rt=\(status) (\(latency))\n"
        return CLIExecutionResult(exitCode: exitCode, stdout: line)
    }

    private func runDemo(json: Bool) -> CLIExecutionResult {
        let config = (try? configStore.loadConfig()) ?? QuillConfig()
        let engine = DemoMockEngine(phrase: config.demoPhrase)
        let steps = engine.previewSteps().map(\.combined)
        let payload = DemoPayload(steps: steps, finalText: engine.finalizedText(), networkCalls: 0)
        if json {
            return okJSON(command: "demo", data: payload)
        }
        return CLIExecutionResult(exitCode: .ok, stdout: "demo: \(payload.finalText) (networkCalls=0)\n")
    }

    private func runConfig(args: [String], json: Bool) -> CLIExecutionResult {
        guard let sub = args.first else {
            return usageError(command: "config", message: "Expected 'show' or 'set <key> <value>'", json: json)
        }
        switch sub {
        case "show":
            do {
                let config = try configStore.loadConfig()
                return json ? okJSON(command: "config", data: config) : okPlain(config)
            } catch {
                return errorResult(
                    command: "config",
                    exitCode: .ioOrAudioError,
                    code: "IO_ERROR",
                    message: "\(error)",
                    json: json
                )
            }
        case "set":
            guard args.count == 3 else {
                return usageError(command: "config", message: "Usage: quill config set <key> <value>", json: json)
            }
            do {
                let updated = try configStore.updateConfig { cfg in
                    try cfg.apply(key: args[1], value: args[2])
                }
                return json ? okJSON(command: "config", data: updated) : okPlain(updated)
            } catch let error as ConfigError {
                let code: CLIExitCode = error == .lockTimeout ? .ioOrAudioError : .usageError
                return errorResult(
                    command: "config",
                    exitCode: code,
                    code: "CONFIG_ERROR",
                    message: error.description,
                    json: json
                )
            } catch {
                return errorResult(
                    command: "config",
                    exitCode: .ioOrAudioError,
                    code: "IO_ERROR",
                    message: "\(error)",
                    json: json
                )
            }
        default:
            return usageError(command: "config", message: "Unknown config subcommand: \(sub)", json: json)
        }
    }

    private func runDoctor(strict: Bool, json: Bool) -> CLIExecutionResult {
        let perms = permissionsProvider()
        let healthy = configStore.isConfigDirectoryHealthy()
        let payload = DoctorPayload(
            version: QuillVersion.current,
            tccSubject: PermissionAttribution.cliHostTerminal.rawValue,
            configDirHealthy: healthy,
            microphone: perms.microphone.rawValue,
            accessibilityTrusted: perms.accessibilityTrusted,
            postEventAccess: perms.postEventAccess,
            hotkeyBackend: perms.hotkeyBackend.rawValue,
            testMode: isTestMode
        )
        let exitCode: CLIExitCode = (strict && !perms.isFullyReady) ? .permissionMissing : .ok
        if json {
            let encoder = makeEncoder()
            let errorBody = exitCode == .ok ? nil : JSONErrorBody(
                code: "PERMISSION_MISSING",
                message: "Host terminal lacks full TCC permissions"
            )
            let env = JSONEnvelope(ok: exitCode == .ok, command: "doctor", data: payload, error: errorBody)
            let text = encode(env, with: encoder)
            return CLIExecutionResult(exitCode: exitCode, stdout: text + "\n")
        }
        let line = "doctor: version=\(payload.version) tccSubject=\(payload.tccSubject) healthy=\(healthy)\n"
        return CLIExecutionResult(exitCode: exitCode, stdout: line)
    }

    private func okJSON<T: Encodable>(command: String, data: T) -> CLIExecutionResult {
        let env = JSONEnvelope(ok: true, command: command, data: data, error: nil)
        return CLIExecutionResult(exitCode: .ok, stdout: encode(env, with: makeEncoder()) + "\n")
    }

    private func okPlain(_ config: QuillConfig) -> CLIExecutionResult {
        CLIExecutionResult(exitCode: .ok, stdout: encode(config, with: makeEncoder()) + "\n")
    }

    private func usageError(command: String, message: String, json: Bool) -> CLIExecutionResult {
        errorResult(command: command, exitCode: .usageError, code: "USAGE_ERROR", message: message, json: json)
    }

    private func errorResult(
        command: String,
        exitCode: CLIExitCode,
        code: String,
        message: String,
        json: Bool
    ) -> CLIExecutionResult {
        if json {
            let env = JSONEnvelope<String>(
                ok: false,
                command: command,
                data: nil,
                error: JSONErrorBody(code: code, message: message)
            )
            return CLIExecutionResult(exitCode: exitCode, stdout: encode(env, with: makeEncoder()) + "\n")
        }
        return CLIExecutionResult(exitCode: exitCode, stderr: "\(message)\n")
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func encode<T: Encodable>(_ value: T, with encoder: JSONEncoder) -> String {
        guard let data = try? encoder.encode(value),
              let text = String(bytes: data, encoding: .utf8) else {
            return "{\"ok\":false}"
        }
        return text
    }
}
