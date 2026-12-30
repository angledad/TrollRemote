#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^HIDKeyCallback)(uint8_t keyCode);
typedef void (^HIDStatusCallback)(NSString *status, BOOL connected);

@interface HIDBridge : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isListening;
@property (nonatomic, readonly) BOOL isRemoteConnected;
@property (nonatomic, copy, nullable) HIDKeyCallback onKeyDown;
@property (nonatomic, copy, nullable) HIDStatusCallback onStatusChanged;

- (void)startListening;
- (void)stopListening;

/// Normalized portrait screen coordinates (0.0 ~ 1.0)
- (void)tapAtNormalizedX:(double)nx y:(double)ny;
- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny;
- (void)swipeFromX:(double)startX
                 y:(double)startY
               toX:(double)endX
                 y:(double)endY
          duration:(double)durationSec;

@end

NS_ASSUME_NONNULL_END
