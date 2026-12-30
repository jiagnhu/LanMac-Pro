// Default probe only checks API availability. --exercise creates a temporary
// display and waits for it to be removed after the last strong reference drops,
// then does so again: macOS has to take both for the same monitor.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ColorSync/ColorSync.h>
#include <stdio.h>
#include <string.h>

@protocol DisplayBridgeAPI <NSObject>
+ (BOOL)isSupported;
+ (id<DisplayBridgeAPI>)create;
- (CGDirectDisplayID)displayID;
@end

static BOOL waitForDisplay(CGDirectDisplayID displayID, BOOL expected) {
    NSTimeInterval end = NSProcessInfo.processInfo.systemUptime + 5;
    do {
        // CGDisplayIsOnline can return -1 for a removed display, not 0.
        // Verify membership in a complete, successfully read display list.
        CGDirectDisplayID displays[64];
        uint32_t count = 0;
        if (CGGetOnlineDisplayList(64, displays, &count) == kCGErrorSuccess && count < 64) {
            BOOL online = NO;
            for (uint32_t i = 0; i < count; i++) {
                if (displays[i] == displayID) { online = YES; break; }
            }
            if (online == expected) return YES;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    } while (NSProcessInfo.processInfo.systemUptime < end);
    return NO;
}

// How macOS tells monitors apart. It keeps a record for each of them.
static NSString *identity(CGDirectDisplayID displayID) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    if (!uuid) return nil;
    NSString *text = CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
    CFRelease(uuid);
    return text;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        BOOL exercise = argc == 2 && strcmp(argv[1], "--exercise") == 0;
        BOOL unavailable = argc == 2 && strcmp(argv[1], "--expect-unsupported") == 0;
        if (argc != 1 && !exercise && !unavailable) {
            fprintf(stderr, "Usage: %s [--expect-unsupported | --exercise]\n", argv[0]);
            return 2;
        }
        Class<DisplayBridgeAPI> bridge = NSClassFromString(@"LMVirtualDisplay");
        if (!bridge || ![bridge respondsToSelector:@selector(isSupported)] ||
            ![bridge respondsToSelector:@selector(create)]) {
            fprintf(stderr, "FAIL: LMVirtualDisplay bridge or factory is missing\n");
            return 1;
        }
        if (unavailable) {
            if ([bridge isSupported] || [bridge create] != nil) {
                fprintf(stderr, "FAIL: unavailable bridge did not return nil\n");
                return 1;
            }
            puts("PASS: unsupported runtime returns nil");
            return 0;
        }
        if (![bridge isSupported]) {
            fprintf(stderr, "FAIL: runtime does not support virtual displays\n");
            return 1;
        }
        if (!exercise) {
            puts("PASS: virtual display API available (no display created)");
            return 0;
        }
        NSString *first = nil;
        for (int round = 0; round < 2; round++) {
            CGDirectDisplayID displayID = kCGNullDirectDisplay;
            __weak id<DisplayBridgeAPI> weakOwner = nil;
            @autoreleasepool {
                id<DisplayBridgeAPI> owner = [bridge create];
                weakOwner = owner;
                displayID = owner.displayID;
                if (!displayID || !waitForDisplay(displayID, YES)) {
                    fprintf(stderr, "FAIL: display did not come online\n");
                    return 1;
                }
                NSString *found = identity(displayID);
                if (!found || (first && ![first isEqualToString:found])) {
                    fprintf(stderr, "FAIL: macOS takes it for another monitor, %s and %s\n", first.UTF8String ?: "-", found.UTF8String ?: "-");
                    return 1;
                }
                first = found;
                if (round == 1) {
                    // Two at once have to differ.
                    id<DisplayBridgeAPI> second = [bridge create];
                    if (!second || !waitForDisplay(second.displayID, YES) || [first isEqualToString:identity(second.displayID) ?: first]) {
                        fprintf(stderr, "FAIL: no second display next to the first\n");
                        return 1;
                    }
                }
                // From the second display of a process on, macOS does not tell that process the mode, only the size.
                CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
                size_t width = mode ? CGDisplayModeGetPixelWidth(mode) : (size_t)CGDisplayBounds(displayID).size.width;
                size_t height = mode ? CGDisplayModeGetPixelHeight(mode) : (size_t)CGDisplayBounds(displayID).size.height;
                double frequency = mode ? CGDisplayModeGetRefreshRate(mode) : 0;
                if (mode) CGDisplayModeRelease(mode);
                printf("Virtual display %u, %zux%zu, %.2f Hz\n", owner.displayID, width, height, frequency);
                if (width != 1920 || height != 1080 ||
                    (frequency > 0 && (frequency < 59.9 || frequency > 60.1))) {
                    fprintf(stderr, "FAIL: wrong size or refresh rate\n");
                    return 1;
                }
            }
            if (weakOwner) {
                fprintf(stderr, "FAIL: virtual display owner still retained after pool drained\n");
                return 1;
            }
            if (!waitForDisplay(displayID, NO)) {
                fprintf(stderr, "FAIL: display still online after release\n");
                return 1;
            }
        }
        puts("PASS: temporary display created and released twice, one monitor for macOS");
        return 0;
    }
}
