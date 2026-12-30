#import "HIDBridge.h"
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#import <mach/mach_time.h>

typedef double IOHIDFloat;
typedef void *IOHIDEventSystemClientRef;
typedef void *IOHIDEventRef;
typedef void *IOHIDServiceClientRef;

typedef void (*IOHIDEventSystemClientEventCallback)(void *target,
                                                    void *refcon,
                                                    IOHIDServiceClientRef service,
                                                    IOHIDEventRef event);

typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreate)(CFAllocatorRef allocator);
typedef IOHIDEventSystemClientRef (*fn_IOHIDEventSystemClientCreateWithType)(CFAllocatorRef allocator,
                                                                             int type,
                                                                             CFDictionaryRef attributes);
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

static const int kClientTypeAdmin   = 0;
static const int kClientTypeMonitor = 2;

static const uint32_t kHIDEventTypeKeyboard  = 3;
static const uint32_t kHIDEventTypeDigitizer = 11;

static const uint32_t kHIDFieldKeyboardUsagePage = (3u << 16) | 0u;
static const uint32_t kHIDFieldKeyboardUsage     = (3u << 16) | 1u;
static const uint32_t kHIDFieldKeyboardDown      = (3u << 16) | 2u;

static const uint32_t kHIDFieldIsBuiltIn = (0u << 16) | 4u;
static const uint32_t kHIDDigitizerTransducerHand = 3;
static const uint32_t kHIDFieldDigitizerMajorRadius        = (11u << 16) | 20u;
static const uint32_t kHIDFieldDigitizerMinorRadius        = (11u << 16) | 21u;
static const uint32_t kHIDFieldDigitizerIsDisplayIntegrated = (11u << 16) | 25u;

static const uint32_t kHIDDigitizerEventRange     = 1u << 0;
static const uint32_t kHIDDigitizerEventTouch     = 1u << 1;
static const uint32_t kHIDDigitizerEventPosition  = 1u << 2;
static const uint32_t kHIDDigitizerEventAttribute = 1u << 6;

static const uint64_t kFallbackTouchSenderID = 0x8000000817319372ULL;

@interface HIDBridge () <CBCentralManagerDelegate, CBPeripheralDelegate> {
    void *_iokitHandle;
    IOHIDEventSystemClientRef _listenClient;
    IOHIDEventSystemClientRef _dispatchClient;
    dispatch_queue_t _touchQueue;

    fn_IOHIDEventSystemClientCreate _createClient;
    fn_IOHIDEventSystemClientCreateWithType _createClientWithType;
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
}
@property (nonatomic, readwrite) BOOL isListening;
@property (nonatomic, readwrite) BOOL isIOKitReady;
@property (nonatomic, readwrite) uint64_t detectedTouchSenderID;
@property (nonatomic, strong, nullable) id axServer;
@property (nonatomic, assign) Class axEventRepClass;
@property (nonatomic, strong, nullable) CBCentralManager *centralManager;
@property (nonatomic, strong) NSMutableArray<CBPeripheral *> *trackedPeripherals;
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
        _trackedPeripherals = [NSMutableArray array];
        [self loadIOKitSymbols];
        [self loadAccessibilityTouchBridge];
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

- (void)emitKeyPage:(uint32_t)page usage:(uint32_t)usage isDown:(BOOL)down source:(NSString *)src {
    HIDKeyCallback cb = self.onKeyEvent;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(page, usage, down, src);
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

- (void)loadAccessibilityTouchBridge {
    NSBundle *axBundle = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityUtilities.framework"];
    [axBundle load];
    NSBundle *axpiBundle = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityPhysicalInteraction.framework"];
    [axpiBundle load];

    Class srvCls = objc_getClass("AXBackBoardServer");
    Class repCls = objc_getClass("AXEventRepresentation");
    SEL srvSel = NSSelectorFromString(@"server");
    if (srvCls && [srvCls respondsToSelector:srvSel]) {
        self.axServer = ((id (*)(id, SEL))objc_msgSend)(srvCls, srvSel);
    }
    self.axEventRepClass = repCls;
}

- (void)logAXMethods {
    if (self.axServer) {
        unsigned int cnt = 0;
        Method *methods = class_copyMethodList([self.axServer class], &cnt);
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            if ([name rangeOfString:@"postEvent" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [found addObject:name];
            }
        }
        if (methods) free(methods);
        [self emitDiag:[NSString stringWithFormat:@"AXBackBoardServer postEvent方法: %@",
                        found.count ? [found componentsJoinedByString:@", "] : @"无"]];
    } else {
        [self emitDiag:@"AXBackBoardServer 获取失败"];
    }
    if (self.axEventRepClass) {
        unsigned int cnt = 0;
        Method *methods = class_copyMethodList(object_getClass(self.axEventRepClass), &cnt);
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            if ([name rangeOfString:@"HIDEvent" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [name rangeOfString:@"touchRepresentation" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [found addObject:name];
            }
        }
        if (methods) free(methods);
        NSUInteger limit = MIN(found.count, (NSUInteger)5);
        [self emitDiag:[NSString stringWithFormat:@"AXEventRep工厂方法(%lu): %@",
                        (unsigned long)found.count,
                        limit ? [[found subarrayWithRange:NSMakeRange(0, limit)] componentsJoinedByString:@", "] : @"无"]];
    }
}

#pragma mark - Diagnostics (Unfiltered IOHID Services + GameController + CoreBluetooth)

- (void)dumpAllUnfilteredNonSensorServices {
    if (!_createClient || !_copyServices || !_copyServiceProp) return;
    IOHIDEventSystemClientRef scanClient = _createClientWithType
        ? _createClientWithType(kCFAllocatorDefault, kClientTypeAdmin, NULL)
        : _createClient(kCFAllocatorDefault);
    if (!scanClient) return;

    CFArrayRef services = _copyServices(scanClient);
    if (services) {
        CFIndex total = CFArrayGetCount(services);
        NSMutableArray<NSString *> *interesting = [NSMutableArray array];
        for (CFIndex i = 0; i < total; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            CFTypeRef prod  = _copyServiceProp(svc, CFSTR("Product"));
            CFTypeRef trans = _copyServiceProp(svc, CFSTR("Transport"));
            CFTypeRef vid   = _copyServiceProp(svc, CFSTR("VendorID"));
            CFTypeRef page  = _copyServiceProp(svc, CFSTR("PrimaryUsagePage"));

            NSString *name = prod ? [NSString stringWithFormat:@"%@", (__bridge id)prod] : @"";
            NSString *transStr = trans ? [NSString stringWithFormat:@"%@", (__bridge id)trans] : @"";
            int pageInt = (page && [(__bridge id)page isKindOfClass:[NSNumber class]]) ? [(__bridge NSNumber *)page intValue] : -1;
            int vidInt  = (vid  && [(__bridge id)vid  isKindOfClass:[NSNumber class]]) ? [(__bridge NSNumber *)vid  intValue] : -1;

            // Skip Apple internal SPU motion/ambient sensors (page 0xFF00 / 0x0020 with Apple VID)
            BOOL isSensor = ([name rangeOfString:@"SPU" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"Accel" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"Gyro" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"Compass" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"ALS" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"Press" options:NSCaseInsensitiveSearch].location != NSNotFound);
            if (!isSensor && (vidInt != 0x05AC || pageInt == 0x07 || pageInt == 0x0C || pageInt == 0x01 ||
                              [transStr rangeOfString:@"Blue" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
                [interesting addObject:[NSString stringWithFormat:@"%@ [%@ V:%d Pg:%d]",
                                        name.length ? name : @"<无名>", transStr, vidInt, pageInt]];
            }
            if (prod) CFRelease(prod);
            if (trans) CFRelease(trans);
            if (vid) CFRelease(vid);
            if (page) CFRelease(page);
        }
        CFRelease(services);
        [self emitDiag:[NSString stringWithFormat:@"全量扫描 %ld 个服务，非传感器 %lu 个",
                        (long)total, (unsigned long)interesting.count]];
        NSUInteger limit = MIN(interesting.count, (NSUInteger)8);
        for (NSUInteger j = 0; j < limit; j++) {
            [self emitDiag:[NSString stringWithFormat:@"  · %@", interesting[j]]];
        }
    }
    CFRelease(scanClient);
}

- (void)setupGameControllers {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(gcDidConnect:)
                                                 name:GCControllerDidConnectNotification
                                               object:nil];
    NSArray<GCController *> *list = [GCController controllers];
    [self emitDiag:[NSString stringWithFormat:@"GCController 当前识别=%lu 个", (unsigned long)list.count]];
    for (GCController *ctrl in list) {
        [self bindGameController:ctrl];
    }
}

- (void)gcDidConnect:(NSNotification *)note {
    GCController *ctrl = note.object;
    if ([ctrl isKindOfClass:[GCController class]]) {
        [self bindGameController:ctrl];
    }
}

- (void)bindGameController:(GCController *)ctrl {
    [self emitDiag:[NSString stringWithFormat:@"GCController 已绑定: %@ (micro=%d ext=%d)",
                    ctrl.vendorName ?: @"Unknown", ctrl.microGamepad != nil, ctrl.extendedGamepad != nil]];
    __weak typeof(self) weakSelf = self;
    if (ctrl.microGamepad) {
        ctrl.microGamepad.dpad.up.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x52 isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.dpad.down.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x51 isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.dpad.left.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x50 isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.dpad.right.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x4F isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.buttonA.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x28 isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.buttonX.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x29 isDown:YES source:@"GC"];
        };
        ctrl.microGamepad.buttonMenu.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
            if (pressed) [weakSelf emitKeyPage:0x07 usage:0x29 isDown:YES source:@"GC"];
        };
    }
}

#pragma mark - CoreBluetooth Direct Probe

- (void)startBLEProbe {
    if (!self.centralManager) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
    } else if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self probeConnectedBLEDevices];
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) {
        [self probeConnectedBLEDevices];
    } else {
        [self emitDiag:[NSString stringWithFormat:@"CoreBluetooth 状态=%ld", (long)central.state]];
    }
}

- (void)probeConnectedBLEDevices {
    NSArray<CBUUID *> *uuids = @[
        [CBUUID UUIDWithString:@"180F"], // Battery
        [CBUUID UUIDWithString:@"180A"], // Device Info
        [CBUUID UUIDWithString:@"1800"], // Generic Access
        [CBUUID UUIDWithString:@"FF12"], // Chromecast Vendor Service
        [CBUUID UUIDWithString:@"AB5E0001-5A21-4F05-BC7D-AF01F617B64B"] // Google ATV Voice
    ];
    NSArray<CBPeripheral *> *connected = [self.centralManager retrieveConnectedPeripheralsWithServices:uuids];
    [self emitDiag:[NSString stringWithFormat:@"CoreBluetooth 已连外设=%lu 个", (unsigned long)connected.count]];
    for (CBPeripheral *p in connected) {
        [self emitDiag:[NSString stringWithFormat:@"  · BLE: %@", p.name ?: p.identifier.UUIDString]];
        if (p.name && ([p.name rangeOfString:@"Chromecast" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                       [p.name rangeOfString:@"Remote" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            if (![self.trackedPeripherals containsObject:p]) {
                [self.trackedPeripherals addObject:p];
                p.delegate = self;
                [self.centralManager connectPeripheral:p options:nil];
            }
        }
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [self emitDiag:[NSString stringWithFormat:@"BLE 直连成功: %@，探索 GATT 服务…", peripheral.name ?: @"Remote"]];
    [peripheral discoverServices:nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    NSMutableArray<NSString *> *svcs = [NSMutableArray array];
    for (CBService *s in peripheral.services) {
        [svcs addObject:s.UUID.UUIDString];
        [peripheral discoverCharacteristics:nil forService:s];
    }
    [self emitDiag:[NSString stringWithFormat:@"BLE 可见服务(%lu): %@", (unsigned long)svcs.count, [svcs componentsJoinedByString:@", "]]];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    for (CBCharacteristic *c in service.characteristics) {
        if ((c.properties & CBCharacteristicPropertyNotify) || (c.properties & CBCharacteristicPropertyIndicate)) {
            [peripheral setNotifyValue:YES forCharacteristic:c];
            [self emitDiag:[NSString stringWithFormat:@"已订阅 GATT Notify: %@ / %@", service.UUID.UUIDString, c.UUID.UUIDString]];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    NSData *d = characteristic.value;
    if (!d || d.length == 0) return;
    const uint8_t *bytes = (const uint8_t *)d.bytes;
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < d.length; i++) {
        [hex appendFormat:@"%02X ", bytes[i]];
    }
    [self emitDiag:[NSString stringWithFormat:@"[BLE GATT %@] 收到字节: %@", characteristic.UUID.UUIDString, hex]];
}

#pragma mark - Lifecycle

- (BOOL)startListeningWithError:(NSString * _Nullable * _Nullable)errorOut {
    if (!self.isIOKitReady) {
        if (errorOut) *errorOut = @"未能加载 IOKit 私有符号。";
        return NO;
    }
    if (self.isListening) return YES;

    // Report AXBackBoardServer status & methods
    [self logAXMethods];

    // Start IOHID monitor
    if (_createClientWithType) {
        _listenClient = _createClientWithType(kCFAllocatorDefault, kClientTypeMonitor, NULL);
    }
    if (!_listenClient) {
        _listenClient = _createClient(kCFAllocatorDefault);
    }
    if (_listenClient) {
        if (_setMatchingMultiple) {
            NSArray *matches = @[
                @{@"PrimaryUsagePage": @(0x01)},
                @{@"PrimaryUsagePage": @(0x07)},
                @{@"PrimaryUsagePage": @(0x0C)},
                @{@"PrimaryUsagePage": @(0x0D)}
            ];
            _setMatchingMultiple(_listenClient, (__bridge CFArrayRef)matches);
        }
        _schedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        _registerCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
    }

    [self dumpAllUnfilteredNonSensorServices];
    [self setupGameControllers];
    [self startBLEProbe];

    self.isListening = YES;
    return YES;
}

- (void)stopListening {
    if (!self.isListening) return;
    if (_listenClient) {
        if (_unregisterCb) _unregisterCb(_listenClient, sHIDEventCallback, (__bridge void *)self, NULL);
        _unschedule(_listenClient, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        CFRelease(_listenClient);
        _listenClient = NULL;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self name:GCControllerDidConnectNotification object:nil];
    for (CBPeripheral *p in self.trackedPeripherals) {
        [self.centralManager cancelPeripheralConnection:p];
    }
    [self.trackedPeripherals removeAllObjects];
    self.isListening = NO;
}

- (void)handleRawEvent:(IOHIDEventRef)event {
    uint32_t type = _getType(event);
    if (type == kHIDEventTypeDigitizer) {
        if (_getSenderID && self.detectedTouchSenderID == 0) {
            uint64_t sid = _getSenderID(event);
            if (sid != 0 && sid != kFallbackTouchSenderID) {
                self.detectedTouchSenderID = sid;
                [self emitDiag:[NSString stringWithFormat:@"捕获真机触摸屏 SenderID=0x%llX", sid]];
            }
        }
        return;
    }
    if (type == kHIDEventTypeKeyboard) {
        uint32_t page = (uint32_t)_getInt(event, kHIDFieldKeyboardUsagePage);
        uint32_t usage = (uint32_t)_getInt(event, kHIDFieldKeyboardUsage);
        BOOL isDown = (_getInt(event, kHIDFieldKeyboardDown) != 0);
        [self emitKeyPage:page usage:usage isDown:isDown source:@"EventSys"];
    }
}

#pragma mark - Dual Touch Injection (AXBackBoardServer + IOHID)

- (void)dispatchHIDTouchEvent:(IOHIDEventRef)parent {
    if (!parent) return;

    // Path 1: Apple Accessibility BackBoard IPC (AXBackBoardServer + AXEventRepresentation)
    if (self.axServer && self.axEventRepClass) {
        id rep = nil;
        SEL repSel3 = NSSelectorFromString(@"representationWithHIDEvent:hidStreamIdentifier:clientID:");
        SEL repSel2 = NSSelectorFromString(@"representationWithHIDEvent:hidStreamIdentifier:");
        if ([self.axEventRepClass respondsToSelector:repSel3]) {
            rep = ((id (*)(id, SEL, IOHIDEventRef, NSString *, NSString *))objc_msgSend)(
                self.axEventRepClass, repSel3, parent, @"UIApplicationEvents", nil);
        } else if ([self.axEventRepClass respondsToSelector:repSel2]) {
            rep = ((id (*)(id, SEL, IOHIDEventRef, NSString *))objc_msgSend)(
                self.axEventRepClass, repSel2, parent, @"UIApplicationEvents");
        }
        if (rep) {
            SEL post2 = NSSelectorFromString(@"postEvent:systemEvent:");
            SEL post3 = NSSelectorFromString(@"postEvent:afterNamedTap:includeTaps:");
            SEL post1 = NSSelectorFromString(@"postEvent:");
            if ([self.axServer respondsToSelector:post2]) {
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(self.axServer, post2, rep, YES);
                return;
            }
            if ([self.axServer respondsToSelector:post3]) {
                ((void (*)(id, SEL, id, id, id))objc_msgSend)(self.axServer, post3, rep, nil, nil);
                return;
            }
            if ([self.axServer respondsToSelector:post1]) {
                ((void (*)(id, SEL, id))objc_msgSend)(self.axServer, post1, rep);
                return;
            }
        }
    }

    // Path 2: Fallback IOHIDEventSystemClientDispatchEvent
    if (_dispatchClient && _dispatchEvent) {
        _dispatchEvent(_dispatchClient, parent);
    }
}

- (void)sendFingerPhaseWithX:(double)nx
                           y:(double)ny
                   eventMask:(uint32_t)mask
                       range:(BOOL)range
                       touch:(BOOL)touch {
    if (!_isIOKitReady) return;
    uint64_t ts = mach_absolute_time();
    uint64_t senderID = (self.detectedTouchSenderID != 0) ? self.detectedTouchSenderID : kFallbackTouchSenderID;

    IOHIDEventRef parent = _createDigitizer(
        kCFAllocatorDefault, ts, kHIDDigitizerTransducerHand,
        0, 0, mask, 0,
        nx, ny, 0.0, 0.0, 0.0,
        range ? 1 : 0, touch ? 1 : 0, 0
    );
    if (!parent) return;

    _setInt(parent, kHIDFieldIsBuiltIn, 1);
    _setInt(parent, kHIDFieldDigitizerIsDisplayIntegrated, 1);

    IOHIDEventRef finger = _createFinger(
        kCFAllocatorDefault, ts, 1, 2, mask,
        nx, ny, 0.0, touch ? 1.0 : 0.0, 0.0,
        range ? 1 : 0, touch ? 1 : 0, 0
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
    [self dispatchHIDTouchEvent:parent];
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
            if (i == 0) usleep(70000);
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
