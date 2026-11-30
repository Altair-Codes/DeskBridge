#import "VirtualDisplayBridge.h"

@protocol DBCGVirtualDisplayModeProtocol <NSObject>
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@protocol DBCGVirtualDisplayDescriptorProtocol <NSObject>
@property (nonatomic, copy) NSString *name;
@property (nonatomic) NSUInteger maxPixelsWide;
@property (nonatomic) NSUInteger maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t serialNum;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic) CGPoint whitePoint;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id display, NSError * _Nullable error);
@end

@protocol DBCGVirtualDisplaySettingsProtocol <NSObject>
@property (nonatomic) NSUInteger hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

@protocol DBCGVirtualDisplayProtocol <NSObject>
- (nullable instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

@interface DBVirtualDisplaySession ()
@property (nonatomic, strong, nullable) id<DBCGVirtualDisplayProtocol> virtualDisplay;
@property (nonatomic, readwrite) CGDirectDisplayID displayID;
@end

@implementation DBVirtualDisplaySession

+ (BOOL)isAvailable {
    return NSClassFromString(@"CGVirtualDisplay") != Nil
        && NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil
        && NSClassFromString(@"CGVirtualDisplaySettings") != Nil
        && NSClassFromString(@"CGVirtualDisplayMode") != Nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                        logicalWidth:(NSUInteger)logicalWidth
                       logicalHeight:(NSUInteger)logicalHeight
                         refreshRate:(double)refreshRate
                   sizeInMillimeters:(CGSize)sizeInMillimeters
                        serialNumber:(uint32_t)serialNumber
                  terminationHandler:(void (^ _Nullable)(void))terminationHandler {
    self = [super init];
    if (!self) {
        return nil;
    }
    if (![DBVirtualDisplaySession isAvailable]) {
        return nil;
    }

    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    id<DBCGVirtualDisplayDescriptorProtocol> descriptor = [[descriptorClass alloc] init];
    if (!descriptor) {
        return nil;
    }

    descriptor.name = name;
    descriptor.maxPixelsWide = logicalWidth * 2;
    descriptor.maxPixelsHigh = logicalHeight * 2;
    descriptor.sizeInMillimeters = (sizeInMillimeters.width > 0 && sizeInMillimeters.height > 0)
        ? sizeInMillimeters
        : CGSizeMake(597.0, 336.0);
    descriptor.vendorID = 0x4442;
    descriptor.productID = 0x4844;
    descriptor.serialNum = serialNumber;
    descriptor.redPrimary = CGPointMake(0.680, 0.320);
    descriptor.greenPrimary = CGPointMake(0.265, 0.690);
    descriptor.bluePrimary = CGPointMake(0.150, 0.060);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
    descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    if (terminationHandler) {
        descriptor.terminationHandler = ^(id _unusedDisplay, NSError * _Nullable _unusedError) {
            terminationHandler();
        };
    }

    id<DBCGVirtualDisplayProtocol> display = [[displayClass alloc] initWithDescriptor:descriptor];
    if (!display || display.displayID == kCGNullDirectDisplay) {
        return nil;
    }

    self.virtualDisplay = display;
    self.displayID = display.displayID;

    if (![self applyLogicalWidth:logicalWidth logicalHeight:logicalHeight refreshRate:refreshRate]) {
        self.virtualDisplay = nil;
        self.displayID = kCGNullDirectDisplay;
        return nil;
    }
    return self;
}

- (BOOL)applyLogicalWidth:(NSUInteger)logicalWidth
            logicalHeight:(NSUInteger)logicalHeight
              refreshRate:(double)refreshRate {
    if (!self.virtualDisplay) {
        return NO;
    }
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    double rate = refreshRate > 0 ? refreshRate : 60.0;
    id mode = [[modeClass alloc] initWithWidth:logicalWidth height:logicalHeight refreshRate:rate];
    if (!mode) {
        return NO;
    }
    id<DBCGVirtualDisplaySettingsProtocol> settings = [[settingsClass alloc] init];
    settings.hiDPI = 1;
    settings.modes = @[mode];
    return [self.virtualDisplay applySettings:settings];
}

- (void)invalidate {
    self.virtualDisplay = nil;
    self.displayID = kCGNullDirectDisplay;
}

- (void)dealloc {
    _virtualDisplay = nil;
}

@end
