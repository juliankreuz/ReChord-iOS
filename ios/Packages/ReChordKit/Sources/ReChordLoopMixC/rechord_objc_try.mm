// ReChordLoopMixC — Objective-C++ NSException guard for Apple AVFAudio APIs that raise
// uncatchable NSExceptions (e.g. AVAudioEngine connect/prepare/start on USB DAC route changes).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#import <Foundation/Foundation.h>
#include "rechord_objc_try.h"
#include <string.h>

extern "C" bool rechord_objc_try_block(
    NS_NOESCAPE void (^ _Nonnull block)(void),
    char * _Nullable name_buf,
    size_t name_buf_size,
    char * _Nullable reason_buf,
    size_t reason_buf_size
) {
    @try {
        if (block != nil) {
            block();
        }
        return true;
    } @catch (NSException *exception) {
        @autoreleasepool {
            if (name_buf != NULL && name_buf_size > 0) {
                NSString *name = exception.name ?: @"NSException";
                const char *utf8Name = [name UTF8String];
                if (utf8Name != NULL) {
                    strlcpy(name_buf, utf8Name, name_buf_size);
                } else {
                    name_buf[0] = '\0';
                }
            }
            if (reason_buf != NULL && reason_buf_size > 0) {
                NSString *reason = exception.reason ?: @"Unknown Objective-C exception";
                const char *utf8Reason = [reason UTF8String];
                if (utf8Reason != NULL) {
                    strlcpy(reason_buf, utf8Reason, reason_buf_size);
                } else {
                    reason_buf[0] = '\0';
                }
            }
        }
        return false;
    }
}
