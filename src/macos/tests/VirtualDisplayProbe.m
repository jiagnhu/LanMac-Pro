// Default probe only checks API availability. --exercise creates a temporary
// display and waits for it to be removed after the last strong reference drops.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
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
            CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
            size_t width = mode ? CGDisplayModeGetPixelWidth(mode) : 0;
            size_t height = mode ? CGDisplayModeGetPixelHeight(mode) : 0;
            double frequency = mode ? CGDisplayModeGetRefreshRate(mode) : 0;
            if (mode) CGDisplayModeRelease(mode);
            printf("Virtual display %u, %zux%zu, %.2f Hz\n", owner.displayID, width, height, frequency);
            if (width != 1920 || height != 1080 ||
                (frequency > 0 && (frequency < 59.9 || frequency > 60.1))) return 1;
        }
        if (weakOwner) {
            fprintf(stderr, "FAIL: virtual display owner still retained after pool drained\n");
            return 1;
        }
        if (!waitForDisplay(displayID, NO)) {
            fprintf(stderr, "FAIL: display still online after release\n");
            return 1;
        }
        puts("PASS: temporary display created and released");
        return 0;
    }
}
