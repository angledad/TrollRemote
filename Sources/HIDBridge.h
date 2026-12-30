#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^HIDKeyCallback)(uint32_t usagePage, uint32_t usage, BOOL isDown, NSString *source);
typedef void (^HIDDiagCallback)(NSString *message);

@interface HIDBridge : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isListening;
@property (nonatomic, copy, nullable) HIDKeyCallback onKeyEvent;
@property (nonatomic, copy, nullable) HIDDiagCallback onDiagnosticLog;

/// 0 = AXBackBoard Points, 1 = AXBackBoard Pixels, 2 = AXBackBoard Normalized, 3 = AXPIFingerEventSender
@property (nonatomic, assign) NSInteger touchMode;

- (BOOL)startListeningWithError:(NSString * _Nullable * _Nullable)errorOut;
- (void)stopListening;

/// Normalized coordinates (0.0 ~ 1.0) in portrait screen space
- (void)tapAtNormalizedX:(double)nx y:(double)ny;
- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny;
- (void)swipeFromX:(double)startX
                 y:(double)startY
               toX:(double)endX
                 y:(double)endY
          duration:(double)durationSec;

- (void)testSwipeWithMode:(NSInteger)mode;

@end

NS_ASSUME_NONNULL_END
