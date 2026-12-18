import Foundation
import QuillCore
import Testing

@Suite("QuillModels")
struct QuillModelsTests {
    @Test("config defaults match M1 specification")
    func configDefaults() throws {
        let cfg = QuillConfig()
        #expect(cfg.schemaVersion == 1)
        #expect(cfg.engineMode == .demo)
        #expect(cfg.llmEnabled == false)
        #expect(cfg.llmTimeoutMs == 5_000)
        #expect(cfg.primaryShortcut == .functionKey)
        #expect(cfg.commandShortcut == .controlOptionSpace)
        #expect(cfg.doubleTapLatchEnabled == true)
        #expect(cfg.historyLimit == 50)
        try cfg.validate()
    }

    @Test("shortcut binding properties and display names")
    func shortcutBindings() {
        #expect(ShortcutBinding.functionKey.isSingleModifier)
        #expect(ShortcutBinding.rightOption.isSingleModifier)
        #expect(ShortcutBinding.rightCommand.isSingleModifier)
        #expect(!ShortcutBinding.f5Key.isSingleModifier)
        #expect(!ShortcutBinding.optionSpace.isSingleModifier)
        #expect(!ShortcutBinding.controlOptionSpace.isSingleModifier)
        for binding in ShortcutBinding.allCases {
            #expect(!binding.displayName.isEmpty)
        }
    }

    @Test("config apply updates valid keys")
    func configApplyValidKeys() throws {
        var cfg = QuillConfig()
        try cfg.apply(key: "historyLimit", value: "25")
        try cfg.apply(key: "llmTimeoutMs", value: "3000")
        try cfg.apply(key: "engineMode", value: "rtOnly")
        try cfg.apply(key: "primaryShortcut", value: "optionSpace")
        try cfg.apply(key: "commandShortcut", value: "rightCommand")
        try cfg.apply(key: "islandDisplayMode", value: "primaryScreen")
        try cfg.apply(key: "doubleTapLatchEnabled", value: "false")
        try cfg.apply(key: "showLiveTranscript", value: "no")
        try cfg.apply(key: "llmEnabled", value: "1")
        try cfg.apply(key: "demoPhrase", value: "Hello")
        #expect(cfg.historyLimit == 25)
        #expect(cfg.llmTimeoutMs == 3_000)
        #expect(cfg.engineMode == .rtOnly)
        #expect(cfg.primaryShortcut == .optionSpace)
        #expect(cfg.commandShortcut == .rightCommand)
        #expect(cfg.islandDisplayMode == .primaryScreen)
        #expect(!cfg.doubleTapLatchEnabled)
        #expect(!cfg.showLiveTranscript)
        #expect(cfg.llmEnabled)
        #expect(cfg.demoPhrase == "Hello")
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
            InvalidConfigCase("primaryShortcut", "nope"),
            InvalidConfigCase("doubleTapLatchEnabled", "maybe"),
            InvalidConfigCase("demoPhrase", "   ")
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
        #expect(QuillVersion.current == "0.1.0")
        #expect(QuillVersion.bundleIdentifier == "com.nocoo.quill")
        #expect(QuillVersion.cliBundleIdentifier == "com.nocoo.quill.cli")
    }
}
