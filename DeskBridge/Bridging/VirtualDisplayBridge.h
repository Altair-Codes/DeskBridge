#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface DBVirtualDisplaySession : NSObject

+ (BOOL)isAvailable;

- (nullable instancetype)initWithName:(NSString *)name
                        logicalWidth:(NSUInteger)logicalWidth
                       logicalHeight:(NSUInteger)logicalHeight
                         refreshRate:(double)refreshRate
                   sizeInMillimeters:(CGSize)sizeInMillimeters
                        serialNumber:(uint32_t)serialNumber
                  terminationHandler:(void (^ _Nullable)(void))terminationHandler;

@property (nonatomic, readonly) CGDirectDisplayID displayID;
@property (nonatomic, readonly) NSUInteger maxPixelsWide;
@property (nonatomic, readonly) NSUInteger maxPixelsHigh;

- (BOOL)applyLogicalWidth:(NSUInteger)logicalWidth
            logicalHeight:(NSUInteger)logicalHeight
              refreshRate:(double)refreshRate;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
