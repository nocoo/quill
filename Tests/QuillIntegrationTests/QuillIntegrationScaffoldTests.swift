import QuillPlatform
import Testing

@Suite("QuillIntegrationScaffold")
struct QuillIntegrationScaffoldTests {
    @Test("links QuillPlatform target")
    func linksPlatform() {
        #expect(QuillPlatformMarker.name == "QuillPlatform")
    }
}
