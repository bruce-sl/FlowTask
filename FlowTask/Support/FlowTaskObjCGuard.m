#import "FlowTaskObjCGuard.h"

BOOL FTGuardRun(void (NS_NOESCAPE ^ block)(void), NSString * _Nullable * _Nullable errorMessage) {
    @try {
        block();
        if (errorMessage != NULL) {
            *errorMessage = nil;
        }
        return YES;
    } @catch (NSException *exception) {
        if (errorMessage != NULL) {
            NSString *reason = exception.reason ?: @"(无原因)";
            *errorMessage = [NSString stringWithFormat:@"%@: %@", exception.name, reason];
        }
        return NO;
    }
}
