import Foundation
import ObjCAudioExceptionBridge
import Testing

@Suite("ObjCAudioExceptionBridge")
struct ObjCAudioExceptionBridgeTests {
    @Test("returns nil when block succeeds")
    func succeedsWithoutException() {
        var ran = false
        let error = QuillCatchObjCException {
            ran = true
        }
        #expect(ran)
        #expect(error == nil)
    }

    @Test("captures NSException into NSError")
    func capturesException() {
        let error = QuillCatchObjCException {
            NSException(name: .genericException, reason: "boom", userInfo: nil).raise()
        } as NSError?
        #expect(error != nil)
        #expect(error?.domain == "com.nocoo.quill.objc-exception")
        #expect(error?.localizedDescription == "boom")
        #expect(error?.userInfo["exceptionName"] as? String == NSExceptionName.genericException.rawValue)
    }

    @Test("uses fallback message when NSException reason is nil")
    func capturesExceptionWithoutReason() {
        let error = QuillCatchObjCException {
            NSException(name: .internalInconsistencyException, reason: nil, userInfo: nil).raise()
        } as NSError?
        #expect(error != nil)
        #expect(error?.localizedDescription == "Unknown Objective-C exception")
    }
}
