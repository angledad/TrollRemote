#import "HIDBridge.h"
#import <UIKit/UIKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <unistd.h>

static const unsigned int kAXHandTouchDown = 1;
static const unsigned int kAXHandTouchMove = 2;
static const unsigned int kAXHandTouchLift = 6;

@interface HIDBridge () <CBCentralManagerDelegate, CBPeripheralDelegate> {
    dispatch_queue_t _touchQueue;
    CGSize _screenPoints;
    CGFloat _screenScale;
}
@property (nonatomic, readwrite) BOOL isListening;
@property (nonatomic, strong, nullable) id axServer;
@property (nonatomic, assign) Class axEventRepClass;
@property (nonatomic, strong, nullable) id axpiSender;
@property (nonatomic, strong, nullable) CBCentralManager *centralManager;
@property (nonatomic, strong) NSMutableArray<CBPeripheral *> *trackedPeripherals;
@end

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
        _touchMode = 0; // Default: AXBackBoardServer Points
        CGRect bounds = [UIScreen mainScreen].bounds;
        _screenPoints = bounds.size;
        _screenScale = [UIScreen mainScreen].scale;
        [self loadAccessibilityFrameworks];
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

- (void)loadAccessibilityFrameworks {
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityUtilities.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityPhysicalInteraction.framework"] load];

    Class srvCls = objc_getClass("AXBackBoardServer");
    SEL srvSel = NSSelectorFromString(@"server");
    if (srvCls && [srvCls respondsToSelector:srvSel]) {
        self.axServer = ((id (*)(id, SEL))objc_msgSend)(srvCls, srvSel);
    }
    self.axEventRepClass = objc_getClass("AXEventRepresentation");

    Class senderCls = objc_getClass("AXPIFingerEventSender");
    if (senderCls) {
        self.axpiSender = [[senderCls alloc] init];
    }
}

- (void)logAXPIDetails {
    [self emitDiag:[NSString stringWithFormat:@"屏幕尺寸: %.0fx%.0f @%.0fx | AXServer=%d | AXPISender=%d",
                    _screenPoints.width, _screenPoints.height, _screenScale,
                    self.axServer != nil, self.axpiSender != nil]];

    if (self.axpiSender) {
        unsigned int cnt = 0;
        Method *methods = class_copyMethodList([self.axpiSender class], &cnt);
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            if ([name rangeOfString:@"perform" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [name rangeOfString:@"send" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [found addObject:name];
            }
        }
        if (methods) free(methods);
        NSUInteger limit = MIN(found.count, (NSUInteger)6);
        [self emitDiag:[NSString stringWithFormat:@"AXPISender方法(%lu): %@",
                        (unsigned long)found.count,
                        limit ? [[found subarrayWithRange:NSMakeRange(0, limit)] componentsJoinedByString:@", "] : @"无"]];
    }

    // Also inspect AXPIEventSender class if present
    Class evSenderCls = objc_getClass("AXPIEventSender");
    if (evSenderCls) {
        unsigned int cnt = 0;
        Method *methods = class_copyMethodList(evSenderCls, &cnt);
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            if ([name rangeOfString:@"send" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [found addObject:name];
            }
        }
        if (methods) free(methods);
        [self emitDiag:[NSString stringWithFormat:@"AXPIEventSender方法: %@",
                        found.count ? [found componentsJoinedByString:@", "] : @"无"]];
    }
}

#pragma mark - CoreBluetooth Chromecast Remote Reader

- (void)startBLE {
    if (!self.centralManager) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
    } else if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    } else {
        [self emitDiag:[NSString stringWithFormat:@"蓝牙状态=%ld（请保持蓝牙开启）", (long)central.state]];
    }
}

- (void)connectPairedChromecastRemote {
    NSArray<CBUUID *> *uuids = @[
        [CBUUID UUIDWithString:@"1812"],
        [CBUUID UUIDWithString:@"180F"],
        [CBUUID UUIDWithString:@"180A"],
        [CBUUID UUIDWithString:@"FF12"]
    ];
    NSArray<CBPeripheral *> *connected = [self.centralManager retrieveConnectedPeripheralsWithServices:uuids];
    BOOL foundRemote = NO;
    for (CBPeripheral *p in connected) {
        if (p.name && ([p.name rangeOfString:@"Chromecast" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                       [p.name rangeOfString:@"Remote" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            foundRemote = YES;
            if (![self.trackedPeripherals containsObject:p]) {
                [self.trackedPeripherals addObject:p];
            }
            p.delegate = self;
            [self.centralManager connectPeripheral:p options:nil];
            [self emitDiag:[NSString stringWithFormat:@"正在接管蓝牙遥控器: %@", p.name]];
        }
    }
    if (!foundRemote) {
        [self emitDiag:@"未找到已连接的 Chromecast Remote，请先在系统蓝牙里连接它"];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [self emitDiag:[NSString stringWithFormat:@"已接管 %@，正在订阅按键通道(2A4D)…", peripheral.name ?: @"Remote"]];
    [peripheral discoverServices:@[[CBUUID UUIDWithString:@"1812"]]];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    [self emitDiag:@"遥控器断开连接，正在自动重连…"];
    if (self.isListening) {
        [self.centralManager connectPeripheral:peripheral options:nil];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    for (CBService *s in peripheral.services) {
        [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A4D"]] forService:s];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    for (CBCharacteristic *c in service.characteristics) {
        if ((c.properties & CBCharacteristicPropertyNotify) || (c.properties & CBCharacteristicPropertyIndicate)) {
            [peripheral setNotifyValue:YES forCharacteristic:c];
            [self emitDiag:@"谷歌遥控器按键通道 (1812/2A4D) 已就绪！"];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    NSData *d = characteristic.value;
    if (!d || d.length == 0) return;
    const uint8_t *bytes = (const uint8_t *)d.bytes;
    uint8_t code = bytes[0];
    // 0x00 is key-release report
    if (code == 0x00) return;
    // Emit Chromecast BLE key code with custom page 0xCC
    [self emitKeyPage:0xCC usage:code isDown:YES source:@"Chromecast"];
}

#pragma mark - Lifecycle

- (BOOL)startListeningWithError:(NSString * _Nullable * _Nullable)errorOut {
    if (self.isListening) return YES;
    self.isListening = YES;
    [self logAXPIDetails];
    [self startBLE];
    return YES;
}

- (void)stopListening {
    if (!self.isListening) return;
    self.isListening = NO;
    for (CBPeripheral *p in self.trackedPeripherals) {
        [self.centralManager cancelPeripheralConnection:p];
    }
    [self.trackedPeripherals removeAllObjects];
}

#pragma mark - Touch Injection (AXBackBoardServer + AXPIFingerEventSender)

- (CGPoint)pointForNormalizedX:(double)nx y:(double)ny mode:(NSInteger)mode {
    if (mode == 1) {
        // Pixels
        return CGPointMake(nx * _screenPoints.width * _screenScale,
                           ny * _screenPoints.height * _screenScale);
    } else if (mode == 2) {
        // Normalized 0~1
        return CGPointMake(nx, ny);
    }
    // Mode 0 & 3: Screen Points
    return CGPointMake(nx * _screenPoints.width, ny * _screenPoints.height);
}

- (BOOL)postAXTouchPhase:(unsigned int)handType nx:(double)nx ny:(double)ny mode:(NSInteger)mode {
    if (!self.axServer || !self.axEventRepClass) return NO;
    SEL factorySel = NSSelectorFromString(@"touchRepresentationWithHandType:location:");
    SEL postSel = NSSelectorFromString(@"postEvent:systemEvent:");
    if (![self.axEventRepClass respondsToSelector:factorySel] ||
        ![self.axServer respondsToSelector:postSel]) {
        return NO;
    }

    CGPoint pt = [self pointForNormalizedX:nx y:ny mode:mode];
    id rep = ((id (*)(id, SEL, unsigned int, CGPoint))objc_msgSend)(
        self.axEventRepClass, factorySel, handType, pt);
    if (!rep) return NO;

    // Ensure generated event flags and path identity if setters exist
    SEL genSel = NSSelectorFromString(@"setIsGeneratedEvent:");
    if ([rep respondsToSelector:genSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, genSel, YES);
    }
    SEL hidTimeSel = NSSelectorFromString(@"setUseOriginalHIDTime:");
    if ([rep respondsToSelector:hidTimeSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, hidTimeSel, YES);
    }

    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(self.axServer, postSel, rep, YES);
    return YES;
}

- (BOOL)postAXPIFingerPhase:(int)phase nx:(double)nx ny:(double)ny {
    if (!self.axpiSender) return NO;
    CGPoint pt = CGPointMake(nx * _screenPoints.width, ny * _screenPoints.height);
    NSDictionary *dict = @{@(1): [NSValue valueWithCGPoint:pt]};
    NSArray *arr = @[@{@"point": [NSValue valueWithCGPoint:pt], @"force": @(phase == 2 ? 0.0 : 1.0)}];

    SEL selDict = nil;
    SEL selArr  = nil;
    if (phase == 0) {
        selDict = NSSelectorFromString(@"performDownWithTouchesByFingerIdentifier:");
        selArr  = NSSelectorFromString(@"performDownWithTouches:");
    } else if (phase == 1) {
        selDict = NSSelectorFromString(@"performMoveWithTouchesByFingerIdentifier:");
        selArr  = NSSelectorFromString(@"performMoveWithTouches:");
    } else {
        selDict = NSSelectorFromString(@"performUpWithTouchesByFingerIdentifier:");
        selArr  = NSSelectorFromString(@"performUpWithTouches:");
    }

    if ([self.axpiSender respondsToSelector:selDict]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.axpiSender, selDict, dict);
        return YES;
    }
    if ([self.axpiSender respondsToSelector:selArr]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.axpiSender, selArr, arr);
        return YES;
    }
    return NO;
}

- (void)performSwipeWithMode:(NSInteger)mode
                       fromX:(double)startX y:(double)startY
                         toX:(double)endX   y:(double)endY
                    duration:(double)durationSec {
    dispatch_async(_touchQueue, ^{
        int steps = 16;
        useconds_t stepDelay = (useconds_t)((durationSec / steps) * 1000000.0);
        if (stepDelay < 5000) stepDelay = 5000;

        if (mode == 3) {
            BOOL ok = [self postAXPIFingerPhase:0 nx:startX ny:startY];
            if (!ok) {
                [self emitDiag:@"AXPISender 方法名不匹配，请看上方方法列表"];
                return;
            }
            usleep(stepDelay);
            for (int i = 1; i <= steps; i++) {
                double t = (double)i / (double)steps;
                double eased = 1.0 - (1.0 - t) * (1.0 - t);
                [self postAXPIFingerPhase:1
                                       nx:(startX + (endX - startX) * eased)
                                       ny:(startY + (endY - startY) * eased)];
                usleep(stepDelay);
            }
            [self postAXPIFingerPhase:2 nx:endX ny:endY];
        } else {
            BOOL ok = [self postAXTouchPhase:kAXHandTouchDown nx:startX ny:startY mode:mode];
            if (!ok) {
                [self emitDiag:@"AXBackBoardServer 构造事件返回 nil"];
                return;
            }
            usleep(stepDelay);
            for (int i = 1; i <= steps; i++) {
                double t = (double)i / (double)steps;
                double eased = 1.0 - (1.0 - t) * (1.0 - t);
                [self postAXTouchPhase:kAXHandTouchMove
                                    nx:(startX + (endX - startX) * eased)
                                    ny:(startY + (endY - startY) * eased)
                                  mode:mode];
                usleep(stepDelay);
            }
            [self postAXTouchPhase:kAXHandTouchLift nx:endX ny:endY mode:mode];
        }
    });
}

- (void)testSwipeWithMode:(NSInteger)mode {
    [self performSwipeWithMode:mode fromX:0.50 y:0.78 toX:0.50 y:0.22 duration:0.18];
}

- (void)tapAtNormalizedX:(double)nx y:(double)ny {
    NSInteger mode = self.touchMode;
    dispatch_async(_touchQueue, ^{
        if (mode == 3) {
            [self postAXPIFingerPhase:0 nx:nx ny:ny];
            usleep(40000);
            [self postAXPIFingerPhase:2 nx:nx ny:ny];
        } else {
            [self postAXTouchPhase:kAXHandTouchDown nx:nx ny:ny mode:mode];
            usleep(40000);
            [self postAXTouchPhase:kAXHandTouchLift nx:nx ny:ny mode:mode];
        }
    });
}

- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny {
    NSInteger mode = self.touchMode;
    dispatch_async(_touchQueue, ^{
        for (int i = 0; i < 2; i++) {
            if (mode == 3) {
                [self postAXPIFingerPhase:0 nx:nx ny:ny];
                usleep(35000);
                [self postAXPIFingerPhase:2 nx:nx ny:ny];
            } else {
                [self postAXTouchPhase:kAXHandTouchDown nx:nx ny:ny mode:mode];
                usleep(35000);
                [self postAXTouchPhase:kAXHandTouchLift nx:nx ny:ny mode:mode];
            }
            if (i == 0) usleep(75000);
        }
    });
}

- (void)swipeFromX:(double)startX
                 y:(double)startY
               toX:(double)endX
                 y:(double)endY
          duration:(double)durationSec {
    [self performSwipeWithMode:self.touchMode fromX:startX y:startY toX:endX y:endY duration:durationSec];
}

@end
