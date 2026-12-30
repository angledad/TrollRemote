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
@property (nonatomic, strong, nullable) id axpiEventSender;
@property (nonatomic, strong, nullable) id axpiFingerSender;
@property (nonatomic, assign) Class axEventRepClass;
@property (nonatomic, assign) Class axFingerModelClass;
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
        _touchMode = 0;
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

    self.axEventRepClass = objc_getClass("AXEventRepresentation");
    self.axFingerModelClass = objc_getClass("AXPIFingerModel");

    Class evSenderCls = objc_getClass("AXPIEventSender");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (evSenderCls && [evSenderCls respondsToSelector:sharedSel]) {
        self.axpiEventSender = ((id (*)(id, SEL))objc_msgSend)(evSenderCls, sharedSel);
    } else if (evSenderCls) {
        self.axpiEventSender = [[evSenderCls alloc] init];
    }

    Class fingerSenderCls = objc_getClass("AXPIFingerEventSender");
    if (fingerSenderCls) {
        self.axpiFingerSender = [[fingerSenderCls alloc] init];
    }
}

- (void)logAXPIInfo {
    uint64_t evSid = 0;
    SEL sidSel = NSSelectorFromString(@"senderID");
    if (self.axpiEventSender && [self.axpiEventSender respondsToSelector:sidSel]) {
        evSid = ((uint64_t (*)(id, SEL))objc_msgSend)(self.axpiEventSender, sidSel);
    }
    [self emitDiag:[NSString stringWithFormat:@"AXPIEventSender=%d (sid=0x%llX) | FingerSender=%d | FingerModel=%d",
                    self.axpiEventSender != nil, evSid,
                    self.axpiFingerSender != nil, self.axFingerModelClass != Nil]];

    if (self.axFingerModelClass) {
        unsigned int cnt = 0;
        Method *methods = class_copyMethodList(object_getClass(self.axFingerModelClass), &cnt);
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        for (unsigned int i = 0; i < cnt; i++) {
            [found addObject:NSStringFromSelector(method_getName(methods[i]))];
        }
        if (methods) free(methods);
        [self emitDiag:[NSString stringWithFormat:@"AXPIFingerModel类方法: %@",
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
        }
    }
    if (!foundRemote) {
        [self emitDiag:@"未找到已连接的 Chromecast Remote，请先在系统蓝牙里连接它"];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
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
    if (code == 0x00) return;
    [self emitKeyPage:0xCC usage:code isDown:YES source:@"Chromecast"];
}

#pragma mark - Lifecycle

- (BOOL)startListeningWithError:(NSString * _Nullable * _Nullable)errorOut {
    if (self.isListening) return YES;
    self.isListening = YES;
    [self logAXPIInfo];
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

#pragma mark - Touch Injection via AXPIEventSender & AXPIFingerEventSender

- (BOOL)sendViaAXPIEventSenderPhase:(unsigned int)handType nx:(double)nx ny:(double)ny normalized:(BOOL)useNorm {
    if (!self.axpiEventSender || !self.axEventRepClass) return NO;
    SEL factorySel = NSSelectorFromString(@"touchRepresentationWithHandType:location:");
    SEL sendSel = NSSelectorFromString(@"sendEventRepresentation:");
    if (![self.axEventRepClass respondsToSelector:factorySel] ||
        ![self.axpiEventSender respondsToSelector:sendSel]) {
        return NO;
    }

    @try {
        CGPoint pt = useNorm
            ? CGPointMake(nx, ny)
            : CGPointMake(nx * _screenPoints.width, ny * _screenPoints.height);
        id rep = ((id (*)(id, SEL, unsigned int, CGPoint))objc_msgSend)(
            self.axEventRepClass, factorySel, handType, pt);
        if (!rep) return NO;

        SEL genSel = NSSelectorFromString(@"setIsGeneratedEvent:");
        if ([rep respondsToSelector:genSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, genSel, YES);
        }
        SEL hidTimeSel = NSSelectorFromString(@"setUseOriginalHIDTime:");
        if ([rep respondsToSelector:hidTimeSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, hidTimeSel, YES);
        }

        ((void (*)(id, SEL, id))objc_msgSend)(self.axpiEventSender, sendSel, rep);
        return YES;
    } @catch (NSException *ex) {
        [self emitDiag:[NSString stringWithFormat:@"AXPIEventSender 异常: %@", ex.reason]];
        return NO;
    }
}

- (BOOL)sendViaFingerSenderStringDictPhase:(int)phase nx:(double)nx ny:(double)ny {
    if (!self.axpiFingerSender) return NO;
    @try {
        CGPoint pt = CGPointMake(nx * _screenPoints.width, ny * _screenPoints.height);
        NSDictionary *dict = @{@(1): NSStringFromCGPoint(pt)};
        SEL sel = nil;
        if (phase == 0) sel = NSSelectorFromString(@"performDownWithTouchesByFingerIdentifier:");
        else if (phase == 1) sel = NSSelectorFromString(@"performMoveWithTouchesByFingerIdentifier:");
        else sel = NSSelectorFromString(@"performUpWithTouchesByFingerIdentifier:");

        if ([self.axpiFingerSender respondsToSelector:sel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.axpiFingerSender, sel, dict);
            return YES;
        }
        return NO;
    } @catch (NSException *ex) {
        [self emitDiag:[NSString stringWithFormat:@"FingerSender(StringDict) 异常: %@", ex.reason]];
        return NO;
    }
}

- (id)makeFingerModelAtNormalizedX:(double)nx y:(double)ny pressed:(BOOL)pressed {
    if (!self.axFingerModelClass) return nil;
    CGPoint pt = CGPointMake(nx * _screenPoints.width, ny * _screenPoints.height);
    id model = nil;
    SEL locSel = NSSelectorFromString(@"fingerModelForLocation:");
    if ([self.axFingerModelClass respondsToSelector:locSel]) {
        model = ((id (*)(id, SEL, CGPoint))objc_msgSend)(self.axFingerModelClass, locSel, pt);
    } else {
        model = [[self.axFingerModelClass alloc] init];
        SEL setLoc = NSSelectorFromString(@"setLocation:");
        if (model && [model respondsToSelector:setLoc]) {
            ((void (*)(id, SEL, CGPoint))objc_msgSend)(model, setLoc, pt);
        }
    }
    if (model) {
        SEL setPressed = NSSelectorFromString(@"setPressed:");
        if ([model respondsToSelector:setPressed]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(model, setPressed, pressed);
        }
        SEL setForce = NSSelectorFromString(@"setForce:");
        if ([model respondsToSelector:setForce]) {
            ((void (*)(id, SEL, CGFloat))objc_msgSend)(model, setForce, pressed ? 1.0 : 0.0);
        }
    }
    return model;
}

- (BOOL)sendViaFingerSenderModelPhase:(int)phase nx:(double)nx ny:(double)ny {
    if (!self.axpiFingerSender || !self.axFingerModelClass) return NO;
    @try {
        id model = [self makeFingerModelAtNormalizedX:nx y:ny pressed:(phase != 2)];
        if (!model) return NO;
        NSArray *arr = @[model];
        SEL sel = nil;
        if (phase == 0) sel = NSSelectorFromString(@"performDownWithTouches:");
        else if (phase == 1) sel = NSSelectorFromString(@"performMoveWithTouches:");
        else sel = NSSelectorFromString(@"performUpWithTouches:");

        if ([self.axpiFingerSender respondsToSelector:sel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.axpiFingerSender, sel, arr);
            return YES;
        }
        return NO;
    } @catch (NSException *ex) {
        [self emitDiag:[NSString stringWithFormat:@"FingerSender(Model) 异常: %@", ex.reason]];
        return NO;
    }
}

- (BOOL)sendPhase:(int)phase nx:(double)nx ny:(double)ny mode:(NSInteger)mode {
    unsigned int axType = (phase == 0) ? kAXHandTouchDown : ((phase == 1) ? kAXHandTouchMove : kAXHandTouchLift);
    switch (mode) {
        case 0: return [self sendViaAXPIEventSenderPhase:axType nx:nx ny:ny normalized:NO];
        case 1: return [self sendViaAXPIEventSenderPhase:axType nx:nx ny:ny normalized:YES];
        case 2: return [self sendViaFingerSenderStringDictPhase:phase nx:nx ny:ny];
        case 3: return [self sendViaFingerSenderModelPhase:phase nx:nx ny:ny];
        default: return NO;
    }
}

- (void)performSwipeWithMode:(NSInteger)mode
                       fromX:(double)startX y:(double)startY
                         toX:(double)endX   y:(double)endY
                    duration:(double)durationSec {
    dispatch_async(_touchQueue, ^{
        int steps = 16;
        useconds_t stepDelay = (useconds_t)((durationSec / steps) * 1000000.0);
        if (stepDelay < 5000) stepDelay = 5000;

        if (![self sendPhase:0 nx:startX ny:startY mode:mode]) return;
        usleep(stepDelay);
        for (int i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            double eased = 1.0 - (1.0 - t) * (1.0 - t);
            [self sendPhase:1
                         nx:(startX + (endX - startX) * eased)
                         ny:(startY + (endY - startY) * eased)
                       mode:mode];
            usleep(stepDelay);
        }
        [self sendPhase:2 nx:endX ny:endY mode:mode];
    });
}

- (void)testSwipeWithMode:(NSInteger)mode {
    [self performSwipeWithMode:mode fromX:0.50 y:0.78 toX:0.50 y:0.22 duration:0.18];
}

- (void)tapAtNormalizedX:(double)nx y:(double)ny {
    NSInteger mode = self.touchMode;
    dispatch_async(_touchQueue, ^{
        if (![self sendPhase:0 nx:nx ny:ny mode:mode]) return;
        usleep(40000);
        [self sendPhase:2 nx:nx ny:ny mode:mode];
    });
}

- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny {
    NSInteger mode = self.touchMode;
    dispatch_async(_touchQueue, ^{
        for (int i = 0; i < 2; i++) {
            if (![self sendPhase:0 nx:nx ny:ny mode:mode]) return;
            usleep(35000);
            [self sendPhase:2 nx:nx ny:ny mode:mode];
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
