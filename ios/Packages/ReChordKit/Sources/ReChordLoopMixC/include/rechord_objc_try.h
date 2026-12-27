// ReChordLoopMixC — Minimal Objective-C NSException guard bridge for Apple AVFAudio calls.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#ifndef RECHORD_OBJC_TRY_H
#define RECHORD_OBJC_TRY_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __OBJC__
#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Executes `block` inside an Objective-C `@try/@catch (NSException *)` block.
/// Uses an `NS_NOESCAPE` stack block so Swift callers do not need `withoutActuallyEscaping`
/// (which traps if an `NSException` unwinds past an inner closure retain).
/// Returns `true` if `block` completed without raising an `NSException`.
/// Returns `false` if an `NSException` was caught and writes UTF-8 name/reason strings.
bool rechord_objc_try_block(
    NS_NOESCAPE void (^ _Nonnull block)(void),
    char * _Nullable name_buf,
    size_t name_buf_size,
    char * _Nullable reason_buf,
    size_t reason_buf_size
);

#ifdef __cplusplus
}
#endif
#endif // __OBJC__

#endif // RECHORD_OBJC_TRY_H
