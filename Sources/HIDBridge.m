#import "HIDBridge.h"
#import <dlfcn.h>
#import <unistd.h>
#import <mach/mach_time.h>

// IOKit private HID types & constants (ARM64 iOS)
typedef double IOHIDFloat;
typedef void *IOHIDEventSystemClientRef;
typedef void *IOHIDEventRef;
typedef void *IOHIDServiceClientRef;
typedef void *IOHIDManagerRef;
typedef void *IOHIDDeviceRef;
typedef void *IOHIDValueRef;
typedef void *IOHIDElementRef;

typedef void (*IOHIDEventSystemClientEventCallback)(void *target,
                                                    void *refcon,
                                                    IOHIDServiceClientRef service,
                                                    IOHIDEventRef event);

typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreate)(CFAllocatorRef allocator);
typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreateWithType)(CFAllocatorRef allocator,
                                                                             int type,
                                                                             CFDictionaryRef attributes);
typedef void (*fn_IOHIDEventSystemClientSetMatching)(IOHIDEventSystemClientRef client,
                                                     CFDictionaryRef match);
typedef void (*fn_IOHIDEventSystemClientSetMatchingMultiple)(IOHIDEventSystemClientRef client,
                                                             CFArrayRef matches);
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
typedef CFArrayRef (*fn_IOHIDEventSystemClientCopyServices)(IOHIDEventSystemClientRef client);
typedef CFTypeRef (*fn_IOHIDServiceClientCopyProperty)(IOHIDServiceClientRef service, CFStringRef key);

typedef uint32_t (*fn_IOHIDEventGetType)(IOHIDEventRef event);
typedef uint64_t (*fn_IOHIDEventGetSenderID)(IOHIDEventRef event);
typedef CFIndex (*fn_IOHIDEventGetIntegerValue)(IOHIDEventRef event, uint32_t field);
typedef void (*fn_IOHIDEventSetIntegerValue)(IOHIDEventRef event, uint32_t field, CFIndex value);
typedef void (*fn_IOHIDEventSetFloatValue)(IOHIDEventRef event, uint32_t field, IOHIDFloat value);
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

// IOHIDManager dynamic functions (for direct BLE HID raw capture)
typedef void (*IOHIDValueCallback)(void *context, int result, void *sender, IOHIDValueRef value);
typedef IOHIDManagerRef (*fn_IOHIDManagerCreate)(CFAllocatorRef allocator, uint32_t options);
typedef void (*fn_IOHIDManagerSetDeviceMatching)(IOHIDManagerRef manager, CFDictionaryRef matching);
typedef void (*fn_IOHIDManagerRegisterInputValueCallback)(IOHIDManagerRef manager, IOHIDValueCallback callback, void *context);
typedef void (*fn_IOHIDManagerScheduleWithRunLoop)(IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode);
typedef void (*fn_IOHIDManagerUnscheduleFromRunLoop)(IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode);
typedef int (*fn_IOHIDManagerOpen)(IOHIDManagerRef manager, uint32_t options);
typedef int (*fn_IOHIDManagerClose)(IOHIDManagerRef manager, uint32_t options);
typedef CFSetRef (*fn_IOHIDManagerCopyDevices)(IOHIDManagerRef manager);
typedef CFTypeRef (*fn_IOHIDDeviceGetProperty)(IOHIDDeviceRef device, CFStringRef key);
typedef IOHIDElementRef (*fn_IOHIDValueGetElement)(IOHIDValueRef value);
typedef CFIndex (*fn_IOHIDValueGetIntegerValue)(IOHIDValueRef value);
typedef uint32_t (*fn_IOHIDElementGetUsagePage)(IOHIDElementRef element);
typedef uint32_t (*fn_IOHIDElementGetUsage)(IOHIDElementRef element);

static const int kClientTypeAdmin   = 0;
static const int kClientTypeMonitor = 2;

static const uint32_t kHIDEventTypeVendorDefined = 1;
static const uint32_t kHIDEventTypeButton        = 2;
static const uint32_t kHIDEventTypeKeyboard      = 3;
static const uint32_t kHIDEventTypeDigitizer     = 11;

static const uint32_t kHIDFieldKeyboardUsagePage = (3u << 16) | 0u;
static const uint32_t kHIDFieldKeyboardUsage     = (3u << 16) | 1u;
static const uint32_t kHIDFieldKeyboardDown      = (3u << 16) | 2u;

static const uint32_t kHIDFieldIsBuiltIn         = (0u << 16) | 4u;
static const uint32_t kHIDDigitizerTransducerHand = 3;
static const uint32_t kHIDFieldDigitizerMajorRadius        = (11u << 16) | 20u;
static const uint32_t kHIDFieldDigitizerMinorRadius        = (11u << 16) | 21u;
static const uint32_t kHIDFieldDigitizerIsDisplayIntegrated = (11u << 16) | 25u;

static const uint32_t kHIDDigitizerEventRange    = 1u << 0;
static const uint32_t kHIDDigitizerEventTouch    = 1u << 1;
static const uint32_t kHIDDigitizerEventPosition = 1u << 2;
static const uint32_t kHIDDigitizerEventAttribute = 1u << 6;

static const uint64_t kFallbackTouchSenderID = 0x8000000817319372ULL;

@interface HIDBridge () {
    void *_iokitHandle;
    IOHIDEventSystemClientRef _listenClient;
    IOHIDEventSystemClientRef _dispatchClient;
    IOHIDManagerRef _hidManager;
    dispatch_queue_t _touchQueue;

    fn_IOHIDEventSystemClientCreate _createClient;
    fn_IOHIDEventSystemClientCreateWithType _createClientWithType;
    fn_IOHIDEventSystemClientSetMatching _setMatching;
    fn_IOHIDEventSystemClientSetMatchingMultiple _setMatchingMultiple;
    fn_IOHIDEventSystemClientScheduleWithRunLoop _schedule;
    fn_IOHIDEventSystemClientUnscheduleWithRunLoop _unschedule;
    fn_IOHIDEventSystemClientRegisterEventCallback _registerCb;
    fn_IOHIDEventSystemClientUnregisterEventCallback _unregisterCb;
    fn_IOHIDEventSystemClientDispatchEvent _dispatchEvent;
    fn_IOHIDEventSystemClientCopyServices _copyServices;
    fn_IOHIDServiceClientCopyProperty _copyServiceProp;

    fn_IOHIDEventGetType _getType;
    fn_IOHIDEventGetSenderID _getSenderID;
    fn_IOHIDEventGetIntegerValue _getInt;
    fn_IOHIDEventSetIntegerValue _setInt;
    fn_IOHIDEventSetFloatValue _setFloat;
    fn_IOHIDEventSetSenderID _setSenderID;
    fn_IOHIDEventAppendEvent _appendEvent;
    fn_IOHIDEventCreateDigitizerEvent _createDigitizer;
    fn_IOHIDEventCreateDigitizerFingerEvent _createFinger;

    fn_IOHIDManagerCreate _mgrCreate;
    fn_IOHIDManagerSetDeviceMatching _mgrSetMatching;
    fn_IOHIDManagerRegisterInputValueCallback _mgrRegValCb;
    fn_IOHIDManagerScheduleWithRunLoop _mgrSchedule;
    fn_IOHIDManagerUnscheduleFromRunLoop _mgrUnschedule;
    fn_IOHIDManagerOpen _mgrOpen;
    fn_IOHIDManagerClose _mgrClose;
    fn_IOHIDManagerCopyDevices _mgrCopyDevices;
    fn_IOHIDDeviceGetProperty _devGetProp;
    fn_IOHIDValueGetElement _valGetElem;
    fn_IOHIDValueGetIntegerValue _valGetInt;
    fn_IOHIDElementGetUsagePage _elemGetUsagePage;
    fn_IOHIDElementGetUsage _elemGetUsage;
}
@property (nonatomic, readwrite) BOOL isListening;
@property (nonatomic, readwrite) BOOL isIOKitReady;
@property (nonatomic, readwrite) uint64_t detectedTouchSenderID;
- (void)handleRawEvent:(IOHIDEventRef)event;
- (void)handleManagerValue:(IOHIDValueRef)value;
@end

static void sHIDEventCallback(void *target,
                              void *refcon,
                              IOHIDServiceClientRef service,
                              IOHIDEventRef event) {
    if (!target || !event) return;
    HIDBridge *bridge = (__bridge HIDBridge *)target;
    [bridge handleRawEvent:event];
}

static void sHIDManagerValueCallback(void *context, int result, void *sender, IOHIDValueRef value) {
    if (!context || !value) return;
    HIDBridge *bridge = (__bridge HIDBridge *)context;
    [bridge handleManagerValue:value];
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

- (void)emitDiag:(NSString *)msg {
    HIDDiagCallback cb = self.onDiagnosticLog;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(msg);
        });
    }
}

- (void)loadIOKitSymbols {
    _iokitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!_iokitHandle) {
        _isIOKitReady = NO;
        return;
    }

    _createClient         = dlsym(_iokitHandle, "IOHIDEventSystemClientCreate");
    _createClientWithType = dlsym(_iokitHandle, "IOHIDEventSystemClientCreateWithType");
    _setMatching          = dlsym(_iokitHandle, "IOHIDEventSystemClientSetMatching");
    _setMatchingMultiple  = dlsym(_iokitHandle, "IOHIDEventSystemClientSetMatchingMultiple");
    _schedule             = dlsym(_iokitHandle, "IOHIDEventSystemClientScheduleWithRunLoop");
    _unschedule           = dlsym(_iokitHandle, "IOHIDEventSystemClientUnscheduleWithRunLoop");
    _registerCb           = dlsym(_iokitHandle, "IOHIDEventSystemClientRegisterEventCallback");
    _unregisterCb         = dlsym(_iokitHandle, "IOHIDEventSystemClientUnregisterEventCallback");
    _dispatchEvent        = dlsym(_iokitHandle, "IOHIDEventSystemClientDispatchEvent");
    _copyServices         = dlsym(_iokitHandle, "IOHIDEventSystemClientCopyServices");
    _copyServiceProp      = dlsym(_iokitHandle, "IOHIDServiceClientCopyProperty");

    _getType              = dlsym(_iokitHandle, "IOHIDEventGetType");
    _getSenderID          = dlsym(_iokitHandle, "IOHIDEventGetSenderID");
    _getInt               = dlsym(_iokitHandle, "IOHIDEventGetIntegerValue");
    _setInt               = dlsym(_iokitHandle, "IOHIDEventSetIntegerValue");
    _setFloat             = dlsym(_iokitHandle, "IOHIDEventSetFloatValue");
    _setSenderID          = dlsym(_iokitHandle, "IOHIDEventSetSenderID");
    _appendEvent          = dlsym(_iokitHandle, "IOHIDEventAppendEvent");
    _createDigitizer      = dlsym(_iokitHandle, "IOHIDEventCreateDigitizerEvent");
    _createFinger         = dlsym(_iokitHandle, "IOHIDEventCreateDigitizerFingerEvent");

    _mgrCreate            = dlsym(_iokitHandle, "IOHIDManagerCreate");
    _mgrSetMatching       = dlsym(_iokitHandle, "IOHIDManagerSetDeviceMatching");
    _mgrRegValCb          = dlsym(_iokitHandle, "IOHIDManagerRegisterInputValueCallback");
    _mgrSchedule          = dlsym(_iokitHandle, "IOHIDManagerScheduleWithRunLoop");
    _mgrUnschedule        = dlsym(_iokitHandle, "IOHIDManagerUnscheduleFromRunLoop");
    _mgrOpen              = dlsym(_iokitHandle, "IOHIDManagerOpen");
    _mgrClose             = dlsym(_iokitHandle, "IOHIDManagerClose");
    _mgrCopyDevices       = dlsym(_iokitHandle, "IOHIDManagerCopyDevices");
    _devGetProp           = dlsym(_iokitHandle, "IOHIDDeviceGetProperty");
    _valGetElem           = dlsym(_iokitHandle, "IOHIDValueGetElement");
    _valGetInt            = dlsym(_iokitHandle, "IOHIDValueGetIntegerValue");
    _elemGetUsagePage     = dlsym(_iokitHandle, "IOHIDElementGetUsagePage");
    _elemGetUsage         = dlsym(_iokitHandle, "IOHIDElementGetUsage");

    _isIOKitReady = (_createClient && _schedule && _unschedule && _registerCb &&
                     _dispatchEvent && _getType && _getInt && _setInt &&
                     _setSenderID && _appendEvent && _createDigitizer && _createFinger);

    if (_isIOKitReady) {
        if (_createClientWithType) {
            _dispatchClient = _createClientWithType(kCFAllocatorDefault, kClientTypeAdmin, NULL);
        }
        if (!_dispatchClient) {
            _dispatchClient = _createClient(kCFAllocatorDefault);
        }
    }
}

- (void)inspectConnectedHIDServices {
    if (_listenClient && _copyServices && _copyServiceProp) {
        CFArrayRef services = _copyServices(_listenClient);
        if (services) {
            CFIndex count = CFArrayGetCount(services);
            NSMutableArray<NSString *> *btList = [NSMutableArray array];
            for (CFIndex i = 0; i < count; i++) {
                IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
                CFTypeRef prod   = _copyServiceProp(svc, CFSTR("Product"));
                CFTypeRef trans  = _copyServiceProp(svc, CFSTR("Transport"));
                CFTypeRef vid    = _copyServiceProp(svc, CFSTR("VendorID"));
                CFTypeRef pid    = _copyServiceProp(svc, CFSTR("ProductID"));
                CFTypeRef page   = _copyServiceProp(svc, CFSTR("PrimaryUsagePage"));
                CFTypeRef usage  = _copyServiceProp(svc, CFSTR("PrimaryUsage"));

                NSString *name = prod ? [NSString stringWithFormat:@"%@", (__bridge id)prod] : @"<无名>";
                NSString *transStr = trans ? [NSString stringWithFormat:@"%@", (__bridge id)trans] : @"";
                id vidObj = vid ? (__bridge id)vid : nil;
                id pidObj = pid ? (__bridge id)pid : nil;
                id pageObj = page ? (__bridge id)page : nil;
                id usageObj = usage ? (__bridge id)usage : nil;

                int vidInt = [vidObj isKindOfClass:[NSNumber class]] ? [((NSNumber *)vidObj) intValue] : 0;
                BOOL isBT = ([transStr rangeOfString:@"Blue" options:NSCaseInsensitiveSearch].location != NSNotFound);
                BOOL isNonApple = (vidInt != 0 && vidInt != 0x05AC);
                BOOL isKbdPage = ([pageObj isKindOfClass:[NSNumber class]] &&
                                  ([((NSNumber *)pageObj) intValue] == 0x07 || [((NSNumber *)pageObj) intValue] == 0x0C));

                if (isBT || isNonApple || isKbdPage) {
                    [btList addObject:[NSString stringWithFormat:@"%@ [%@ V:%@ P:%@ Pg:%@ U:%@]",
                                       name, transStr, vidObj ?: @"-", pidObj ?: @"-", pageObj ?: @"-", usageObj ?: @"-"]];
                }
                if (prod) CFRelease(prod);
                if (trans) CFRelease(trans);
                if (vid) CFRelease(vid);
                if (pid) CFRelease(pid);
                if (page) CFRelease(page);
                if (usage) CFRelease(usage);
            }
            CFRelease(services);
            [self emitDiag:[NSString stringWithFormat:@"IOHIDService 共 %ld 个，蓝牙/键盘类 %lu 个",
                            (long)count, (unsigned long)btList.count]];
            NSUInteger limit = MIN(btList.count, (NSUInteger)8);
            for (NSUInteger j = 0; j < limit; j++) {
                [self emitDiag:[NSString stringWithFormat:@"  · %@", btList[j]]];
            }
        } else {
            [self emitDiag:@"IOHIDServiceCopyServices 返回空"];
        }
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

    // 1. Prefer Monitor client so iOS delivers global HID events (keyboard + digitizer senderID)
    NSString *clientMode = @"Default";
    if (_createClientWithType) {
        _listenClient = _createClientWithType(kCFAllocatorDefault, kClientTypeMonitor, NULL);
        if (_listenClient) {
            clientMode = @"Monitor(2)";
        } else {
            _listenClient = _createClientWithType(kCFAllocatorDefault, kClientTypeAdmin, NULL);
            if (_listenClient) clientMode = @"Admin(0)";
        }
    }
    if (!_listenClient) {
        _listenClient = _createClient(kCFAllocatorDefault);
    }
    if (!_listenClient) {
        if (errorOut) *errorOut = @"创建 IOHIDEventSystemClient 失败（缺少巨魔 HID 权限）。";
        return NO;
    }

    // IMPORTANT: On iOS 16, passing NULL to SetMatching clears matching! Pass an array of matching dicts.
    if (_setMatchingMultiple) {
        NSArray *matches = @[
            @{@"PrimaryUsagePage": @(0x01)}, // Generic Desktop (D-Pad / System)
            @{@"PrimaryUsagePage": @(0x07)}, // Keyboard
            @{@"PrimaryUsagePage": @(0x0C)}, // Consumer (TV Remote / Media)
            @{@"PrimaryUsagePage": @(0x0D)}, // Digitizer (Touchscreen for real SenderID)
            @{@"Transport": @"BluetoothLowEnergy"},
            @{@"Transport": @"Bluetooth"}
        ];
        _setMatchingMultiple(_listenClient, (__bridge CFArrayRef)matches);
    } else if (_setMatching) {
        _setMatching(_listenClient, (__bridge CFDictionaryRef)@{});
    }
    _schedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    _registerCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
    [self emitDiag:[NSString stringWithFormat:@"事件监听已启动（模式=%@）", clientMode]];
    [self inspectConnectedHIDServices];

    // 2. Also start IOHIDManager to capture raw BLE HID inputs directly
    if (_mgrCreate && _mgrSetMatching && _mgrRegValCb && _mgrSchedule && _mgrOpen) {
        _hidManager = _mgrCreate(kCFAllocatorDefault, 0);
        if (_hidManager) {
            _mgrSetMatching(_hidManager, NULL);
            _mgrRegValCb(_hidManager, sHIDManagerValueCallback, (__bridge void *)self);
            _mgrSchedule(_hidManager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
            int openRet = _mgrOpen(_hidManager, 0);
            if (openRet == 0) {
                CFSetRef devs = _mgrCopyDevices ? _mgrCopyDevices(_hidManager) : NULL;
                CFIndex devCount = devs ? CFSetGetCount(devs) : 0;
                if (devs) CFRelease(devs);
                [self emitDiag:[NSString stringWithFormat:@"IOHIDManager 打开成功（设备数=%ld）", (long)devCount]];
            } else {
                [self emitDiag:[NSString stringWithFormat:@"IOHIDManager 打开返回码=0x%X", openRet]];
            }
        }
    }

    self.isListening = YES;
    return YES;
}

- (void)stopListening {
    if (!self.isListening) return;
    if (_listenClient) {
        if (_unregisterCb) {
            _unregisterCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
        }
        _unschedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        CFRelease(_listenClient);
        _listenClient = NULL;
    }
    if (_hidManager) {
        if (_mgrUnschedule) _mgrUnschedule(_hidManager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        if (_mgrClose) _mgrClose(_hidManager, 0);
        CFRelease(_hidManager);
        _hidManager = NULL;
    }
    self.isListening = NO;
}

- (void)handleRawEvent:(IOHIDEventRef)event {
    uint32_t type = _getType(event);

    // Dynamically learn the real touchscreen hardware senderID on first finger touch!
    if (type == kHIDEventTypeDigitizer) {
        if (_getSenderID && self.detectedTouchSenderID == 0) {
            uint64_t sid = _getSenderID(event);
            if (sid != 0 && sid != kFallbackTouchSenderID) {
                self.detectedTouchSenderID = sid;
                [self emitDiag:[NSString stringWithFormat:@"已捕获真机触摸屏 SenderID=0x%llX", sid]];
            }
        }
        return;
    }

    if (type == kHIDEventTypeKeyboard) {
        uint32_t usagePage = (uint32_t)_getInt(event, kHIDFieldKeyboardUsagePage);
        uint32_t usage     = (uint32_t)_getInt(event, kHIDFieldKeyboardUsage);
        BOOL isDown        = (_getInt(event, kHIDFieldKeyboardDown) != 0);

        HIDKeyCallback cb = self.onKeyEvent;
        if (cb) {
            dispatch_async(dispatch_get_main_queue(), ^{
                cb(usagePage, usage, isDown, @"EventSys");
            });
        }
        return;
    }

    // Log any other non-sensor HID event types (ignore digitizer/accel/gyro/ambient light/compass)
    if (type != 11 && type != 12 && type != 13 && type != 14 && type != 15 && type != 20 && type != 21 && type != 25) {
        uint64_t sid = _getSenderID ? _getSenderID(event) : 0;
        [self emitDiag:[NSString stringWithFormat:@"捕获事件 Type=%u Sender=0x%llX", type, sid]];
    }
}

- (void)handleManagerValue:(IOHIDValueRef)value {
    if (!_valGetElem || !_valGetInt || !_elemGetUsagePage || !_elemGetUsage) return;
    IOHIDElementRef elem = _valGetElem(value);
    if (!elem) return;
    uint32_t page = _elemGetUsagePage(elem);
    uint32_t usage = _elemGetUsage(elem);
    CFIndex intVal = _valGetInt(value);

    // Filter only Keyboard (0x07), Consumer (0x0C), GenericDesktop D-pad (0x01)
    if (page == 0x07 || page == 0x0C || (page == 0x01 && usage >= 0x80)) {
        if (usage == 0 || usage == 0xFFFFFFFF) return;
        BOOL isDown = (intVal != 0);
        HIDKeyCallback cb = self.onKeyEvent;
        if (cb) {
            dispatch_async(dispatch_get_main_queue(), ^{
                cb(page, usage, isDown, @"HIDMgr");
            });
        }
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
        if (_createClientWithType) {
            _dispatchClient = _createClientWithType(kCFAllocatorDefault, kClientTypeAdmin, NULL);
        }
        if (!_dispatchClient) {
            _dispatchClient = _createClient(kCFAllocatorDefault);
        }
        if (!_dispatchClient) return;
    }

    uint64_t ts = mach_absolute_time();
    uint64_t senderID = (self.detectedTouchSenderID != 0) ? self.detectedTouchSenderID : kFallbackTouchSenderID;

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

    _setInt(parent, kHIDFieldIsBuiltIn, 1);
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
        _setInt(finger, kHIDFieldIsBuiltIn, 1);
        _setInt(finger, kHIDFieldDigitizerIsDisplayIntegrated, 1);
        if (_setFloat) {
            _setFloat(finger, kHIDFieldDigitizerMajorRadius, 0.04);
            _setFloat(finger, kHIDFieldDigitizerMinorRadius, 0.04);
        }
        _appendEvent(parent, finger, 0);
        CFRelease(finger);
    }

    _setSenderID(parent, senderID);
    _dispatchEvent(_dispatchClient, parent);
    CFRelease(parent);
}

- (void)tapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        [self sendFingerPhaseWithX:nx y:ny
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition | kHIDDigitizerEventAttribute)
                             range:YES touch:YES];
        usleep(35000);
        [self sendFingerPhaseWithX:nx y:ny
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                             range:NO touch:NO];
    });
}

- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        for (int i = 0; i < 2; i++) {
            [self sendFingerPhaseWithX:nx y:ny
                             eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition | kHIDDigitizerEventAttribute)
                                 range:YES touch:YES];
            usleep(30000);
            [self sendFingerPhaseWithX:nx y:ny
                             eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                                 range:NO touch:NO];
            if (i == 0) {
                usleep(70000);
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
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition | kHIDDigitizerEventAttribute)
                             range:YES touch:YES];
        usleep(stepDelay);

        for (int i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            double eased = 1.0 - (1.0 - t) * (1.0 - t);
            double cx = startX + (endX - startX) * eased;
            double cy = startY + (endY - startY) * eased;
            [self sendFingerPhaseWithX:cx y:cy
                             eventMask:(kHIDDigitizerEventPosition | kHIDDigitizerEventAttribute)
                                 range:YES touch:YES];
            usleep(stepDelay);
        }

        [self sendFingerPhaseWithX:endX y:endY
                         eventMask:(kHIDDigitizerEventRange | kHIDDigitizerEventTouch | kHIDDigitizerEventPosition)
                             range:NO touch:NO];
    });
}

@end
