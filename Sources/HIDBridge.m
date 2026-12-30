#import "HIDBridge.h"
#import <dlfcn.h>
#import <unistd.h>
#import <mach/mach_time.h>

// IOKit private HID types & constants (ARM64 iOS)
typedef double IOHIDFloat;
typedef void *IOHIDEventSystemClientRef;
typedef void *IOHIDEventRef;
typedef void *IOHIDServiceClientRef;

typedef void (*IOHIDEventSystemClientEventCallback)(void *target,
                                                    void *refcon,
                                                    IOHIDServiceClientRef service,
                                                    IOHIDEventRef event);

typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreate)(CFAllocatorRef allocator);
typedef void (*fn_IOHIDEventSystemClientScheduleWithRunLoop)(IOHIDEventSystemClientRef client,
                                                             CFRunLoopRef runloop,
                                                             CFStringRef mode);
typedef void (*fn_IOHIDEventSystemClientUnscheduleWithRunLoop)(IOHIDEventSystemClientRef client,
                                                               CFRunLoopRef runloop,
                                                               CFStringRef mode);
typedef void (*fn_IOHIDEventSystemClientRegisterEventCallback)(IOHIDEventSystemClientRef client,
                                                               IOHIDEventSystemClientEventCallback callback,
                                                               void *target,
                                                               void *refcon);
typedef void (*fn_IOHIDEventSystemClientUnregisterEventCallback)(IOHIDEventSystemClientRef client,
                                                                 IOHIDEventSystemClientEventCallback callback,
                                                                 void *target,
                                                                 void *refcon);
typedef void (*fn_IOHIDEventSystemClientDispatchEvent)(IOHIDEventSystemClientRef client,
                                                       IOHIDEventRef event);

typedef uint32_t (*fn_IOHIDEventGetType)(IOHIDEventRef event);
typedef CFIndex (*fn_IOHIDEventGetIntegerValue)(IOHIDEventRef event, uint32_t field);
typedef void (*fn_IOHIDEventSetIntegerValue)(IOHIDEventRef event, uint32_t field, CFIndex value);
typedef void (*fn_IOHIDEventSetSenderID)(IOHIDEventRef event, uint64_t senderID);
typedef void (*fn_IOHIDEventAppendEvent)(IOHIDEventRef parent, IOHIDEventRef child, uint32_t options);

typedef IOHIDEventRef (*fn_IOHIDEventCreateDigitizerEvent)(CFAllocatorRef allocator,
                                                           uint64_t timeStamp,
                                                           uint32_t transducerType,
                                                           uint32_t index,
                                                           uint32_t identity,
                                                           uint32_t eventMask,
                                                           uint32_t buttonMask,
                                                           IOHIDFloat x,
                                                           IOHIDFloat y,
                                                           IOHIDFloat z,
                                                           IOHIDFloat tipPressure,
                                                           IOHIDFloat barrelPressure,
                                                           Boolean range,
                                                           Boolean touch,
                                                           uint32_t options);

typedef IOHIDEventRef (*fn_IOHIDEventCreateDigitizerFingerEvent)(CFAllocatorRef allocator,
                                                                 uint64_t timeStamp,
                                                                 uint32_t index,
                                                                 uint32_t identity,
                                                                 uint32_t eventMask,
                                                                 IOHIDFloat x,
                                                                 IOHIDFloat y,
                                                                 IOHIDFloat z,
                                                                 IOHIDFloat tipPressure,
                                                                 IOHIDFloat twist,
                                                                 Boolean range,
                                                                 Boolean touch,
                                                                 uint32_t options);

static const uint32_t kHIDEventTypeKeyboard = 3;
static const uint32_t kHIDFieldKeyboardUsagePage = (3u << 16) | 0u;
static const uint32_t kHIDFieldKeyboardUsage     = (3u << 16) | 1u;
static const uint32_t kHIDFieldKeyboardDown      = (3u << 16) | 2u;

static const uint32_t kHIDDigitizerTransducerHand = 3;
static const uint32_t kHIDFieldDigitizerIsDisplayIntegrated = (11u << 16) | 25u;

static const uint32_t kHIDDigitizerEventRange    = 1u << 0;
static const uint32_t kHIDDigitizerEventTouch    = 1u << 1;
static const uint32_t kHIDDigitizerEventPosition = 1u << 2;

static const uint64_t kTouchSenderID = 0x8000000817319372ULL;

@interface HIDBridge () {
    void *_iokitHandle;
    IOHIDEventSystemClientRef _listenClient;
    IOHIDEventSystemClientRef _dispatchClient;
    dispatch_queue_t _touchQueue;

    fn_IOHIDEventSystemClientCreate _createClient;
    fn_IOHIDEventSystemClientScheduleWithRunLoop _schedule;
    fn_IOHIDEventSystemClientUnscheduleWithRunLoop _unschedule;
    fn_IOHIDEventSystemClientRegisterEventCallback _registerCb;
    fn_IOHIDEventSystemClientUnregisterEventCallback _unregisterCb;
    fn_IOHIDEventSystemClientDispatchEvent _dispatchEvent;
    fn_IOHIDEventGetType _getType;
    fn_IOHIDEventGetIntegerValue _getInt;
    fn_IOHIDEventSetIntegerValue _setInt;
    fn_IOHIDEventSetSenderID _setSenderID;
    fn_IOHIDEventAppendEvent _appendEvent;
    fn_IOHIDEventCreateDigitizerEvent _createDigitizer;
    fn_IOHIDEventCreateDigitizerFingerEvent _createFinger;
}
@property (nonatomic, readwrite) BOOL isListening;
@property (nonatomic, readwrite) BOOL isIOKitReady;
- (void)handleRawEvent:(IOHIDEventRef)event;
@end

static void sHIDEventCallback(void *target,
                              void *refcon,
                              IOHIDServiceClientRef service,
                              IOHIDEventRef event) {
    if (!target || !event) return;
    HIDBridge *bridge = (__bridge HIDBridge *)target;
    [bridge handleRawEvent:event];
}

@implementation HIDBridge

+ (instancetype)shared {
    static HIDBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[HIDBridge alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _touchQueue = dispatch_queue_create("com.angledad.trollremote.touch", DISPATCH_QUEUE_SERIAL);
        [self loadIOKitSymbols];
    }
    return self;
}

- (void)loadIOKitSymbols {
    _iokitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!_iokitHandle) {
        _isIOKitReady = NO;
        return;
    }

    _createClient    = dlsym(_iokitHandle, "IOHIDEventSystemClientCreate");
    _schedule        = dlsym(_iokitHandle, "IOHIDEventSystemClientScheduleWithRunLoop");
    _unschedule      = dlsym(_iokitHandle, "IOHIDEventSystemClientUnscheduleWithRunLoop");
    _registerCb      = dlsym(_iokitHandle, "IOHIDEventSystemClientRegisterEventCallback");
    _unregisterCb    = dlsym(_iokitHandle, "IOHIDEventSystemClientUnregisterEventCallback");
    _dispatchEvent   = dlsym(_iokitHandle, "IOHIDEventSystemClientDispatchEvent");
    _getType         = dlsym(_iokitHandle, "IOHIDEventGetType");
    _getInt          = dlsym(_iokitHandle, "IOHIDEventGetIntegerValue");
    _setInt          = dlsym(_iokitHandle, "IOHIDEventSetIntegerValue");
    _setSenderID     = dlsym(_iokitHandle, "IOHIDEventSetSenderID");
    _appendEvent     = dlsym(_iokitHandle, "IOHIDEventAppendEvent");
    _createDigitizer = dlsym(_iokitHandle, "IOHIDEventCreateDigitizerEvent");
    _createFinger    = dlsym(_iokitHandle, "IOHIDEventCreateDigitizerFingerEvent");

    _isIOKitReady = (_createClient && _schedule && _unschedule && _registerCb &&
                     _dispatchEvent && _getType && _getInt && _setInt &&
                     _setSenderID && _appendEvent && _createDigitizer && _createFinger);

    if (_isIOKitReady) {
        _dispatchClient = _createClient(kCFAllocatorDefault);
    }
}

- (BOOL)startListeningWithError:(NSString * _Nullable * _Nullable)errorOut {
    if (!self.isIOKitReady) {
        if (errorOut) *errorOut = @"未能加载 IOKit 私有符号，请确认通过巨魔 (TrollStore) 安装。";
        return NO;
    }
    if (self.isListening) {
        return YES;
    }

    _listenClient = _createClient(kCFAllocatorDefault);
    if (!_listenClient) {
        if (errorOut) *errorOut = @"创建 IOHIDEventSystemClient 失败（缺少巨魔 HID 权限）。";
        return NO;
    }

    _schedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    _registerCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
    self.isListening = YES;
    return YES;
}

- (void)stopListening {
    if (!self.isListening || !_listenClient) return;
    if (_unregisterCb) {
        _unregisterCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
    }
    _unschedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    CFRelease(_listenClient);
    _listenClient = NULL;
    self.isListening = NO;
}

- (void)handleRawEvent:(IOHIDEventRef)event {
    uint32_t type = _getType(event);
    if (type != kHIDEventTypeKeyboard) return;

    uint32_t usagePage = (uint32_t)_getInt(event, kHIDFieldKeyboardUsagePage);
    uint32_t usage     = (uint32_t)_getInt(event, kHIDFieldKeyboardUsage);
    BOOL isDown        = (_getInt(event, kHIDFieldKeyboardDown) != 0);

    HIDKeyCallback cb = self.onKeyEvent;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(usagePage, usage, isDown);
        });
    }
}

#pragma mark - Touch Injection

- (void)sendFingerPhaseWithX:(double)nx
                           y:(double)ny
                   eventMask:(uint32_t)mask
                       range:(BOOL)range
                       touch:(BOOL)touch {
    if (!_isIOKitReady) return;
    if (!_dispatchClient) {
        _dispatchClient = _createClient(kCFAllocatorDefault);
        if (!_dispatchClient) return;
    }

    uint64_t ts = mach_absolute_time();

    IOHIDEventRef parent = _createDigitizer(
        kCFAllocatorDefault,
        ts,
        kHIDDigitizerTransducerHand,
        0,
        0,
        mask,
        0,
        nx, ny, 0.0,
        0.0, 0.0,
        range ? 1 : 0,
        touch ? 1 : 0,
        0
    );
    if (!parent) return;

    _setInt(parent, kHIDFieldDigitizerIsDisplayIntegrated, 1);

    IOHIDEventRef finger = _createFinger(
        kCFAllocatorDefault,
        ts,
        1,
        2,
        mask,
        nx, ny, 0.0,
        touch ? 1.0 : 0.0,
        0.0,
        range ? 1 : 0,
        touch ? 1 : 0,
        0
    );
    if (finger) {
        _setInt(finger, kHIDFieldDigitizerIsDisplayIntegrated, 1);
        _appendEvent(parent, finger, 0);
        CFRelease(finger);
    }

    _setSenderID(parent, kTouchSenderID);
    _dispatchEvent(_dispatchClient, parent);
    CFRelease(parent);
}

- (void)tapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        [self sendFingerPhaseWithX:nx y:ny
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                             range:YES touch:YES];
        usleep(35000); // 35ms hold
        [self sendFingerPhaseWithX:nx y:ny
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch)
                             range:NO touch:NO];
    });
}

- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        for (int i = 0; i < 2; i++) {
            [self sendFingerPhaseWithX:nx y:ny
                             eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                                 range:YES touch:YES];
            usleep(30000);
            [self sendFingerPhaseWithX:nx y:ny
                             eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch)
                                 range:NO touch:NO];
            if (i == 0) {
                usleep(70000); // 70ms gap between taps
            }
        }
    });
}

- (void)swipeFromX:(double)startX
                 y:(double)startY
               toX:(double)endX
                 y:(double)endY
          duration:(double)durationSec {
    dispatch_async(_touchQueue, ^{
        int steps = 18;
        useconds_t stepDelay = (useconds_t)((durationSec / steps) * 1000000.0);
        if (stepDelay < 4000) stepDelay = 4000;

        [self sendFingerPhaseWithX:startX y:startY
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                             range:YES touch:YES];
        usleep(stepDelay);

        for (int i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            // Smooth ease-out curve for natural swipe inertia
            double eased = 1.0 - (1.0 - t) * (1.0 - t);
            double cx = startX + (endX - startX) * eased;
            double cy = startY + (endY - startY) * eased;
            [self sendFingerPhaseWithX:cx y:cy
                             eventMask:kHIDDigitizerEventPosition
                                 range:YES touch:YES];
            usleep(stepDelay);
        }

        [self sendFingerPhaseWithX:endX y:endY
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch)
                             range:NO touch:NO];
    });
}

@end
