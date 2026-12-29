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
    private let allowedProviders: Set<SpeechProviderID>?
    private let probeHandler: (@Sendable (QuillConfig) -> SpeechProbeReport)?
    private let logsHandler: (@Sendable (Int) -> SpeechDiagnosticsSnapshot)?
    private let isTestMode: Bool

    public init(
        configStore: any QuillConfigStoreProviding,
        permissionsProvider: @escaping @Sendable () -> PermissionsSnapshot,
        allowedProviders: Set<SpeechProviderID>? = nil,
        probeHandler: (@Sendable (QuillConfig) -> SpeechProbeReport)? = nil,
        logsHandler: (@Sendable (Int) -> SpeechDiagnosticsSnapshot)? = nil,
        isTestMode: Bool = false
    ) {
        self.configStore = configStore
        self.permissionsProvider = permissionsProvider
        self.allowedProviders = allowedProviders
        self.probeHandler = probeHandler
        self.logsHandler = logsHandler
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
        case "config":
            return runConfig(args: Array(parsed.args.dropFirst()), json: parsed.json)
        case "doctor":
            return runDoctor(strict: parsed.strict, json: parsed.json)
        case "probe":
            return runProbe(json: parsed.json)
        case "logs":
            return runLogs(args: Array(parsed.args.dropFirst()), json: parsed.json)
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
                code: report.realtime.errorCode ?? "PROBE_ERROR",
                message: report.userGuidance ?? report.realtime.message ?? "Probe failed"
            )
            let env = JSONEnvelope(ok: exitCode == .ok, command: "probe", data: report, error: errorBody)
            return CLIExecutionResult(exitCode: exitCode, stdout: encode(env, with: makeEncoder()) + "\n")
        }
        let status = report.realtime.status
        let latency = report.realtime.latencyMs.map { "\($0)ms" } ?? "-"
        let line = "probe: provider=\(report.provider.rawValue) origin=\(report.gatewayOrigin)"
            + " key=\(report.maskedKey) rt=\(status) (\(latency))\n"
        return CLIExecutionResult(exitCode: exitCode, stdout: line)
    }

    private func runLogs(args: [String], json: Bool) -> CLIExecutionResult {
        var tail = 50
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--tail" {
                guard index + 1 < args.count,
                      let parsed = Int(args[index + 1]),
                      parsed >= 1, parsed <= 500 else {
                    return usageError(
                        command: "logs",
                        message: "Usage: quill logs [--tail <1..500>] [--json]",
                        json: json
                    )
                }
                tail = parsed
                index += 2
            } else {
                return usageError(command: "logs", message: "Unknown logs option: \(arg)", json: json)
            }
        }
        let snapshot: SpeechDiagnosticsSnapshot = if isTestMode {
            SpeechDiagnosticsSnapshot(events: [], droppedWriteCount: 0)
        } else {
            logsHandler?(tail) ?? SpeechDiagnosticsSnapshot(events: [], droppedWriteCount: 0)
        }
        if json {
            let encoder = makeEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let env = JSONEnvelope(ok: true, command: "logs", data: snapshot, error: nil)
            return CLIExecutionResult(exitCode: .ok, stdout: encode(env, with: encoder) + "\n")
        }
        if snapshot.events.isEmpty {
            return CLIExecutionResult(exitCode: .ok, stdout: "No speech diagnostic events.\n")
        }
        let formatter = ISO8601DateFormatter()
        let lines = snapshot.events.map { event -> String in
            let ts = formatter.string(from: event.timestamp)
            let lat = event.latencyMs.map { " latencyMs=\($0)" } ?? ""
            let http = event.httpStatus.map { " http=\($0)" } ?? ""
            let ws = event.wsCloseCode.map { " ws=\($0)" } ?? ""
            return "\(ts) [\(event.severity.rawValue)] \(event.provider.rawValue)/\(event.stage.rawValue)"
                + " \(event.kind.rawValue) reason=\(event.reason.rawValue)\(lat)\(http)\(ws)"
        }
        return CLIExecutionResult(exitCode: .ok, stdout: lines.joined(separator: "\n") + "\n")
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
                let allowed = allowedProviders
                let updated = try configStore.updateConfig { cfg in
                    try cfg.apply(key: args[1], value: args[2], allowedProviders: allowed)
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
