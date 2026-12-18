#import "ObjCAudioExceptionBridge.h"

NSError * _Nullable QuillCatchObjCException(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSString *name = exception.name;
        NSString *reason = exception.reason ?: @"Unknown Objective-C exception";
        return [NSError errorWithDomain:@"com.nocoo.quill.objc-exception"
                                   code:-1
                               userInfo:@{
                                   NSLocalizedDescriptionKey: reason,
                                   @"exceptionName": name
                               }];
    }
}
