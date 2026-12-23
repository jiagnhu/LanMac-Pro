#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// A temporary display. Retain this object while ScreenCaptureKit uses displayID.
/// Callers still need macOS screen recording permission to capture its contents.
@interface LMVirtualDisplay : NSObject
@property (class, nonatomic, readonly) BOOL isSupported;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
+ (nullable instancetype)create NS_SWIFT_NAME(create());
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
