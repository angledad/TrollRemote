#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface KeepAliveManager : NSObject

+ (instancetype)shared;
@property (nonatomic, readonly) BOOL isActive;

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
