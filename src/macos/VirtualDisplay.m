#import "VirtualDisplay.h"
#import <objc/runtime.h>

// CoreGraphics has no public virtual display API on these SDKs. The following
// local types only describe selector ABIs to Clang. Never link private classes.
// A missing class or incompatible selector leaves regular capture available.
@interface LMDescriptorABI : NSObject
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t serialNum, serialNumber, vendorID, productID;
@property (nonatomic) uint32_t maxPixelsWide, maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) CGPoint whitePoint, redPrimary, greenPrimary, bluePrimary;
@end

@interface LMModeABI : NSObject
- (instancetype)initWithWidth:(uint32_t)w height:(uint32_t)h refreshRate:(double)hz;
@end

@interface LMSettingsABI : NSObject
@property (nonatomic) uint32_t hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

@interface LMDisplayABI : NSObject
- (instancetype)initWithDescriptor:(LMDescriptorABI *)descriptor;
- (BOOL)applySettings:(LMSettingsABI *)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

static Class runtimeClass(NSString *name) {
#ifdef LM_DISABLE_VIRTUAL_DISPLAY
    (void)name;
    return Nil;
#else
    return NSClassFromString(name);
#endif
}

// Check the argument/return types in addition to selector presence because the
// API is not covered by Apple's SDK compatibility guarantees.
static BOOL matches(Class cls, SEL selector, const char *result, const char *argument) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != (argument ? 3u : 2u)) return NO;
    char type[96];
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, result)) return NO;
    if (!argument) return YES;
    method_getArgumentType(method, 2, type, sizeof(type));
    return strcmp(type, argument) == 0;
}

static BOOL hasModeInitializer(Class cls) {
    Method method = class_getInstanceMethod(cls, @selector(initWithWidth:height:refreshRate:));
    if (!method || method_getNumberOfArguments(method) != 5) return NO;
    char type[32];
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, @encode(id))) return NO;
    for (unsigned int i = 2; i < 5; ++i) {
        method_getArgumentType(method, i, type, sizeof(type));
        if (strcmp(type, i == 4 ? @encode(double) : @encode(uint32_t))) return NO;
    }
    return YES;
}

static const uint32_t vendor = 0x4c4d, product = 0x1080;

// macOS keeps a record and a colour profile of every monitor that it has ever seen, and looks through all of them
// again and again. A new serial number is a new monitor: with random ones, hundreds of records brought a Mac to a
// halt. So always take the lowest number that no other display of ours has at the moment.
static BOOL isTaken(uint32_t serial) {
    CGDirectDisplayID displays[64];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(64, displays, &count) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayVendorNumber(displays[i]) == vendor && CGDisplayModelNumber(displays[i]) == product
            && CGDisplaySerialNumber(displays[i]) == serial) return YES;
    }
    return NO;
}

@implementation LMVirtualDisplay {
    LMDisplayABI *_display;
}

+ (BOOL)isSupported {
    Class desc = runtimeClass(@"CGVirtualDisplayDescriptor");
    Class mode = runtimeClass(@"CGVirtualDisplayMode");
    Class settings = runtimeClass(@"CGVirtualDisplaySettings");
    Class display = runtimeClass(@"CGVirtualDisplay");
    if (!desc || !mode || !settings || !display) return NO;
    const char *u32 = @encode(uint32_t);
    const char *obj = @encode(id);
    return matches(desc, @selector(setQueue:), "v", obj)
        && matches(desc, @selector(setName:), "v", obj)
        && matches(desc, @selector(setVendorID:), "v", u32)
        && matches(desc, @selector(setProductID:), "v", u32)
        && (matches(desc, @selector(setSerialNum:), "v", u32)
            || matches(desc, @selector(setSerialNumber:), "v", u32))
        && matches(desc, @selector(setMaxPixelsWide:), "v", u32)
        && matches(desc, @selector(setMaxPixelsHigh:), "v", u32)
        && matches(desc, @selector(setSizeInMillimeters:), "v", @encode(CGSize))
        && matches(desc, @selector(setWhitePoint:), "v", @encode(CGPoint))
        && matches(desc, @selector(setRedPrimary:), "v", @encode(CGPoint))
        && matches(desc, @selector(setGreenPrimary:), "v", @encode(CGPoint))
        && matches(desc, @selector(setBluePrimary:), "v", @encode(CGPoint))
        && hasModeInitializer(mode)
        && matches(settings, @selector(setHiDPI:), "v", u32)
        && matches(settings, @selector(setModes:), "v", obj)
        && matches(display, @selector(initWithDescriptor:), obj, obj)
        && matches(display, @selector(applySettings:), @encode(BOOL), obj)
        && matches(display, @selector(displayID), @encode(CGDirectDisplayID), NULL);
}

- (instancetype)initWithDisplay:(LMDisplayABI *)display {
    if ((self = [super init])) {
        _display = display;
        _displayID = display.displayID;
    }
    return self;
}

+ (nullable instancetype)create {
    @synchronized (self) {
        for (uint32_t serial = 1; serial <= 4; serial++) {
            if (isTaken(serial)) continue;
            LMVirtualDisplay *display = [self createWithSerial:serial];
            if (display) return display;
        }
        return nil;
    }
}

+ (nullable instancetype)createWithSerial:(uint32_t)serial {
    @try {
        if (!self.isSupported) return nil;
        Class descriptorClass = runtimeClass(@"CGVirtualDisplayDescriptor");
        Class modeClass = runtimeClass(@"CGVirtualDisplayMode");
        Class settingsClass = runtimeClass(@"CGVirtualDisplaySettings");
        Class displayClass = runtimeClass(@"CGVirtualDisplay");
        LMDescriptorABI *descriptor = [descriptorClass new];
        if (!descriptor) return nil;

        const uint32_t width = 1920, height = 1080;
        descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        descriptor.name = @"LanMac Pro";
        descriptor.maxPixelsWide = width;
        descriptor.maxPixelsHigh = height;
        descriptor.sizeInMillimeters = CGSizeMake(width * 25.4 / 110, height * 25.4 / 110);
        descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
        descriptor.redPrimary = CGPointMake(0.6400, 0.3300);
        descriptor.greenPrimary = CGPointMake(0.3000, 0.6000);
        descriptor.bluePrimary = CGPointMake(0.1500, 0.0600);

        // Sonoma and later require a nonzero vendor and distinct serials.
        descriptor.vendorID = vendor;
        descriptor.productID = product;
        if (matches(descriptorClass, @selector(setSerialNum:), "v", @encode(uint32_t)))
            descriptor.serialNum = serial;
        if (matches(descriptorClass, @selector(setSerialNumber:), "v", @encode(uint32_t)))
            descriptor.serialNumber = serial;

        LMModeABI *mode = [(LMModeABI *)[modeClass alloc]
                           initWithWidth:width height:height refreshRate:60.0];
        LMSettingsABI *settings = [settingsClass new];
        if (!mode || !settings) return nil;
        settings.hiDPI = 0;
        settings.modes = @[mode];
        LMDisplayABI *display = [(LMDisplayABI *)[displayClass alloc] initWithDescriptor:descriptor];
        if (!display || ![display applySettings:settings] ||
            display.displayID == kCGNullDirectDisplay) return nil;
        return [[self alloc] initWithDisplay:display];
    } @catch (NSException *exception) {
        return nil;
    }
}
@end
