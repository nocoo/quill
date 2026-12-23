import Foundation
import QuillCore
import Testing

@Suite("QuillModels")
struct QuillModelsTests {
    @Test("config defaults match specification")
    func configDefaults() throws {
        let cfg = QuillConfig()
        #expect(cfg.schemaVersion == 1)
        #expect(cfg.engineMode == .hybrid)
        #expect(cfg.llmEnabled == true)
        #expect(cfg.llmModel == "group/fast")
        #expect(cfg.llmTimeoutMs == 5_000)
        #expect(cfg.decisionRoute == .googleNative)
        #expect(DecisionRoute.googleNative.title == "原生（带音频）")
        #expect(DecisionRoute.magpieProxy.title == "Magpie")
        #expect(cfg.primaryShortcut == .defaultPrimary)
        #expect(cfg.commandShortcut == .defaultCommand)
        #expect(cfg.doubleTapLatchEnabled == true)
        #expect(cfg.historyLimit == 100)
        try cfg.validate()
    }

    @Test("shortcut specs support modifiers, combos, and formatting")
    func shortcutBindings() {
        #expect(ShortcutSpec.defaultPrimary.isSingleModifier)
        #expect(ShortcutSpec.rightOption.isSingleModifier)
        #expect(!ShortcutSpec.f5Key.isSingleModifier)
        #expect(!ShortcutSpec.optionSpace.isSingleModifier)
        #expect(!ShortcutSpec.defaultCommand.isSingleModifier)
        #expect(ShortcutSpec.parseCLI("rightCommand")?.keyCode == 54)
        #expect(ShortcutSpec.parseCLI("controlOptionSpace") == .defaultCommand)
        #expect(ShortcutSpec.parseCLI("nope") == nil)
        #expect(ShortcutSpec.modifierLabel(for: 63) == "Fn")
        #expect(ShortcutSpec.modifierLabel(for: 61) == "Right ⌥")
        #expect(ShortcutSpec.modifierLabel(for: 99) == nil)
        #expect(ShortcutSpec.modifierFlag(for: 63) == ShortcutSpec.modifierFunction)
        #expect(ShortcutSpec.modifierFlag(for: 55) == ShortcutSpec.modifierCommand)
        #expect(ShortcutSpec.modifierFlag(for: 56) == ShortcutSpec.modifierShift)
        #expect(ShortcutSpec.modifierFlag(for: 59) == ShortcutSpec.modifierControl)
        #expect(ShortcutSpec.modifierFlag(for: 99) == 0)
        let label = ShortcutSpec.formatCombo(
            keyCode: 49,
            modifiers: ShortcutSpec.modifierControl | ShortcutSpec.modifierOption,
            keyLabel: "Space"
        )
        #expect(label == "⌃ + ⌥ + Space")
    }

    @Test("config apply updates valid keys")
    func configApplyValidKeys() throws {
        var cfg = QuillConfig()
        try cfg.apply(key: "historyLimit", value: "25")
        try cfg.apply(key: "llmTimeoutMs", value: "3000")
        try cfg.apply(key: "engineMode", value: "rtOnly")
        try cfg.apply(key: "hybridMergeStrategy", value: "decisionSelect")
        try cfg.apply(key: "llmModel", value: "group/fast")
        try cfg.apply(key: "llmBaseURL", value: "http://127.0.0.1:3425/v1")
        try cfg.apply(key: "decisionRoute", value: "magpieProxy")
        try cfg.apply(key: "primaryShortcut", value: "optionSpace")
        try cfg.apply(key: "commandShortcut", value: "rightCommand")
        try cfg.apply(key: "islandDisplayMode", value: "primaryScreen")
        try cfg.apply(key: "doubleTapLatchEnabled", value: "false")
        try cfg.apply(key: "showLiveTranscript", value: "no")
        try cfg.apply(key: "llmEnabled", value: "1")
        #expect(cfg.historyLimit == 25)
        #expect(cfg.llmTimeoutMs == 3_000)
        #expect(cfg.engineMode == .rtOnly)
        #expect(cfg.hybridMergeStrategy == .decisionSelect)
        #expect(cfg.llmModel == "group/fast")
        #expect(cfg.llmBaseURL == "http://127.0.0.1:3425/v1")
        #expect(cfg.decisionRoute == .magpieProxy)
        #expect(cfg.primaryShortcut == .optionSpace)
        #expect(cfg.commandShortcut.keyCode == 54)
        #expect(cfg.islandDisplayMode == .primaryScreen)
        #expect(!cfg.doubleTapLatchEnabled)
        #expect(!cfg.showLiveTranscript)
        #expect(cfg.llmEnabled)
    }

    @Test("legacy demo engineMode decodes safely to hybrid")
    func legacyDemoDecodesToHybrid() throws {
        let data = Data(#"{"schemaVersion":1,"engineMode":"demo"}"#.utf8)
        let decoded = try JSONDecoder().decode(QuillConfig.self, from: data)
        #expect(decoded.engineMode == .hybrid)
    }

    private struct InvalidConfigCase {
        let key: String
        let value: String
        let expected: ConfigError

        init(_ key: String, _ value: String, _ expected: ConfigError? = nil) {
            self.key = key
            self.value = value
            self.expected = expected ?? .invalidValue(key: key, value: value)
        }
    }

    @Test("config apply rejects invalid keys and values")
    func configRejectsInvalidInputs() {
        var cfg = QuillConfig()
        let cases = [
            InvalidConfigCase("missing", "1", .unknownKey("missing")),
            InvalidConfigCase("historyLimit", "abc"),
            InvalidConfigCase("historyLimit", "-1"),
            InvalidConfigCase("llmTimeoutMs", "bad"),
            InvalidConfigCase("llmTimeoutMs", "500"),
            InvalidConfigCase("engineMode", "nope"),
            InvalidConfigCase("hybridMergeStrategy", "nope"),
            InvalidConfigCase("llmModel", "   "),
            InvalidConfigCase("llmBaseURL", "http://evil.example.com"),
            InvalidConfigCase("decisionRoute", "invalidRoute"),
            InvalidConfigCase("primaryShortcut", "nope"),
            InvalidConfigCase("doubleTapLatchEnabled", "maybe")
        ]
        for item in cases {
            #expect(throws: item.expected) {
                try cfg.apply(key: item.key, value: item.value)
            }
        }
        cfg.schemaVersion = 0
        #expect(throws: ConfigError.invalidValue(key: "schemaVersion", value: "0")) {
            try cfg.validate()
        }
        #expect(!ConfigError.unknownKey("k").description.isEmpty)
        #expect(!ConfigError.invalidValue(key: "k", value: "v").description.isEmpty)
        #expect(!ConfigError.futureSchemaVersion(found: 2, supported: 1).description.isEmpty)
        #expect(!ConfigError.lockTimeout.description.isEmpty)
    }

    @Test("geometry rect helpers and transcript models")
    func geometryAndTranscript() {
        let first = RectValue(x: 0, y: 0, width: 100, height: 50)
        let second = RectValue(x: 50, y: 25, width: 100, height: 50)
        let disjoint = RectValue(x: 200, y: 200, width: 10, height: 10)
        #expect(first.minX == 0 && first.minY == 0 && first.maxX == 100 && first.maxY == 50)
        #expect(first.midX == 50 && first.midY == 25)
        #expect(first.contains(x: 50, y: 25))
        #expect(!first.contains(x: 150, y: 25))
        #expect(first.intersectionArea(with: second) == 1_250)
        #expect(first.intersectionArea(with: disjoint) == 0)

        let screen = ScreenDescriptor(
            displayID: 1,
            frame: first,
            visibleFrame: first,
            safeAreaTop: 32,
            auxiliaryTopLeft: RectValue(x: 0, y: 18, width: 40, height: 32),
            auxiliaryTopRight: RectValue(x: 60, y: 18, width: 40, height: 32),
            backingScaleFactor: 2.0
        )
        let island = IslandVisualGeometry(
            displayID: screen.displayID,
            isNotched: true,
            notchWidth: 20,
            notchHeight: 32,
            panelFrame: first,
            topEdgeY: 50,
            topShoulderRadius: 10
        )
        #expect(screen.backingScaleFactor == 2.0)
        #expect(island.isNotched && island.topShoulderRadius == 10)

        var preview = RealtimeTranscriptPreview()
        #expect(preview.isEmpty)
        preview.confirmed = "Hello "
        preview.hypothesis = "world"
        #expect(!preview.isEmpty)
        #expect(preview.combined == "Hello world")
        #expect(AudioSpectrumFrame.silence.bands.count == 7)
        #expect(AudioSpectrumFrame.silence.isAudioAlive)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let versionFile = repoRoot.appendingPathComponent("VERSION")
        let expectedVersion = (try? String(contentsOf: versionFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(expectedVersion != nil)
        #expect(QuillVersion.current == expectedVersion)
        #expect(QuillVersion.current.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil)
        #expect(QuillVersion.bundleIdentifier == "ai.hexly.quill")
        #expect(QuillVersion.cliBundleIdentifier == "ai.hexly.quill.cli")
    }

    @Test("QuillVersion shows DEV for local launches and semver when installed in Applications")
    func versionDisplayLabel() {
        let installedLabel = QuillVersion.displayLabel(
            bundlePath: "/Applications/Quill.app",
            homeDirectory: "/Users/me"
        )
        let userInstalledLabel = QuillVersion.displayLabel(
            bundlePath: "/Users/me/Applications/Quill.app",
            homeDirectory: "/Users/me/"
        )
        let localBuildLabel = QuillVersion.displayLabel(
            bundlePath: "/Users/me/quill/build/release/Quill.app",
            homeDirectory: "/Users/me"
        )
        let nonBundleLabel = QuillVersion.displayLabel(
            bundlePath: "/Applications/Quill",
            homeDirectory: "/Users/me"
        )
        #expect(installedLabel == "v\(QuillVersion.current)")
        #expect(userInstalledLabel == "v\(QuillVersion.current)")
        #expect(localBuildLabel == "DEV")
        #expect(nonBundleLabel == "DEV")
    }

    @Test("hotword vocabulary merges, deduplicates case-insensitively, caps at 500, removes, and clears")
    func hotwordVocabularyLifecycle() {
        var vocab = HotwordVocabulary(terms: ["Larky", "  ", "larky"])
        #expect(vocab.terms == ["Larky"])
        let added = vocab.merge(["SwiftPM", "LARKY", "Quill"])
        #expect(added == ["SwiftPM", "Quill"])
        #expect(vocab.terms == ["Quill", "SwiftPM", "LARKY"])
        vocab.remove("swiftpm")
        #expect(vocab.terms == ["Quill", "LARKY"])
        let bulk = (0..<520).map { "Term\($0)" }
        _ = vocab.merge(bulk)
        #expect(vocab.terms.count == HotwordVocabulary.maxTerms)
        vocab.clear()
        #expect(vocab.terms.isEmpty)

        var withMap = HotwordVocabulary(terms: ["Larky"], mappings: [VocabularyMapping(wrong: "拉奇", right: "Larky")])
        withMap.remove("Larky")
        #expect(withMap.terms.isEmpty)
        let encoded = try? JSONEncoder().encode(withMap)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(HotwordVocabulary.self, from: $0) }
        #expect(decoded?.terms.isEmpty == true)
        #expect(decoded?.mappings.count == 1)

        let urlErr = ConfigError.invalidValue(key: "larkyBaseURL", value: "https://user:secret@bad.test/path?token=xyz")
        #expect(!urlErr.description.contains("secret") && !urlErr.description.contains("token=xyz"))
    }
}
