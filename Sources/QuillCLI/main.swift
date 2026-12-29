import ApplicationServices
import AVFoundation
import Foundation
import QuillCore
import QuillPlatform
import QuillSpeechGoogle
import QuillSpeechMAI

let paths = QuillPaths.resolve()
let store = FileLockAndAtomicStore(paths: paths)
let speechRegistry = SpeechEngineRegistry.makeValidated([
    MAISpeechEngine(),
    GoogleSpeechEngine()
])
let credentialSources = LocalSpeechCredentialSources(isTestMode: paths.isTestMode)
let diagnostics = SpeechDiagnosticLogger(paths: paths)

let runner = CLIRunner(
    configStore: store,
    permissionsProvider: {
        let micStatus: MicAuthorization = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        default: .notDetermined
        }
        return PermissionsSnapshot(
            microphone: micStatus,
            accessibilityTrusted: AXIsProcessTrusted(),
            postEventAccess: CGPreflightPostEventAccess(),
            hotkeyBackend: AXIsProcessTrusted() ? .sessionTapFallback : .unavailable,
            attribution: .cliHostTerminal
        )
    },
    allowedProviders: Set(speechRegistry.registeredIDs),
    probeHandler: { config in
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: SpeechProbeReport?
            func set(_ report: SpeechProbeReport) { lock.withLock { stored = report } }
            func get() -> SpeechProbeReport? { lock.withLock { stored } }
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        guard let engine = speechRegistry.engine(for: config.speechProvider) else {
            let failure = SpeechFailure(
                provider: config.speechProvider,
                stage: .probe,
                kind: .unknownProvider,
                reason: .unregisteredProvider
            )
            diagnostics.recordFailure(failure, kind: .probeFailed)
            let alert = SpeechErrorPresenter.present(
                failure: failure,
                context: SpeechErrorPresentationContext(providerName: config.speechProvider.rawValue)
            )
            return SpeechProbeReport(
                provider: config.speechProvider,
                gatewayOrigin: "unregistered",
                keySource: CredentialSource.unset.rawValue,
                maskedKey: "unset",
                realtime: ProbeCheckResult(
                    status: "error",
                    errorCode: "unknown_provider",
                    message: alert.detailGuidance
                ),
                failureKind: .unknownProvider,
                userGuidance: alert.detailGuidance,
                exitCodeValue: CLIExitCode.configOrAuthError.rawValue
            )
        }
        let creds = engine.resolveCredentials(from: credentialSources, config: config)
        let network = EphemeralNetworkAdapter(isTestMode: paths.isTestMode)
        let probeTask = Task {
            let report = await engine.probeRealtime(
                credentials: creds,
                transport: network,
                diagnostics: diagnostics,
                timeoutSeconds: 6.0
            )
            box.set(report)
            sem.signal()
        }
        if sem.wait(timeout: .now() + 10.0) == .timedOut {
            probeTask.cancel()
            let failure = SpeechFailure(
                provider: engine.id,
                stage: .probe,
                kind: .handshakeTimeout,
                reason: .handshakeTimeout
            )
            let alert = SpeechErrorPresenter.present(
                failure: failure,
                context: SpeechErrorPresentationContext(providerName: engine.descriptor.shortName)
            )
            return SpeechProbeReport(
                provider: engine.id,
                gatewayOrigin: ErrorSanitizer.endpointSummary(creds.baseURL, apiKey: creds.apiKey ?? ""),
                keySource: creds.source.rawValue,
                maskedKey: creds.maskedKey,
                realtime: ProbeCheckResult(status: "error", errorCode: "timeout", message: alert.detailGuidance),
                failureKind: .handshakeTimeout,
                userGuidance: alert.detailGuidance,
                exitCodeValue: CLIExitCode.upstreamOrNetworkError.rawValue
            )
        }
        return box.get() ?? SpeechProbeReport(
            provider: engine.id,
            gatewayOrigin: ErrorSanitizer.endpointSummary(creds.baseURL, apiKey: creds.apiKey ?? ""),
            keySource: creds.source.rawValue,
            maskedKey: creds.maskedKey,
            realtime: ProbeCheckResult(status: "error", errorCode: "timeout", message: "Probe timed out"),
            failureKind: .handshakeTimeout,
            exitCodeValue: CLIExitCode.upstreamOrNetworkError.rawValue
        )
    },
    logsHandler: { limit in
        diagnostics.readPersistedTail(limit: limit)
    },
    isTestMode: paths.isTestMode
)
let result = runner.run(arguments: Array(CommandLine.arguments.dropFirst()))
diagnostics.flush()
if !result.stdout.isEmpty { FileHandle.standardOutput.write(Data(result.stdout.utf8)) }
if !result.stderr.isEmpty { FileHandle.standardError.write(Data(result.stderr.utf8)) }
exit(result.exitCode.rawValue)
