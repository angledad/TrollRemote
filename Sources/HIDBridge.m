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
}
@property (nonatomic, readwrite) BOOL isListening;
@property (nonatomic, readwrite) BOOL isRemoteConnected;
@property (nonatomic, strong, nullable) id axpiEventSender;
@property (nonatomic, assign) Class axEventRepClass;
@property (nonatomic, strong, nullable) CBCentralManager *centralManager;
@property (nonatomic, strong, nullable) CBPeripheral *remotePeripheral;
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
        [self loadAccessibilityTouchEngine];
    }
    return self;
}

- (void)loadAccessibilityTouchEngine {
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityUtilities.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AccessibilityPhysicalInteraction.framework"] load];

    self.axEventRepClass = objc_getClass("AXEventRepresentation");
    Class senderCls = objc_getClass("AXPIEventSender");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (senderCls && [senderCls respondsToSelector:sharedSel]) {
        self.axpiEventSender = ((id (*)(id, SEL))objc_msgSend)(senderCls, sharedSel);
    } else if (senderCls) {
        self.axpiEventSender = [[senderCls alloc] init];
    }
}

- (void)notifyStatus:(NSString *)status connected:(BOOL)connected {
    self.isRemoteConnected = connected;
    HIDStatusCallback cb = self.onStatusChanged;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(status, connected);
        });
    }
}

#pragma mark - Lifecycle

- (void)startListening {
    if (self.isListening) return;
    self.isListening = YES;
    [self notifyStatus:@"正在连接谷歌遥控器…" connected:NO];

    if (!self.centralManager) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
    } else if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    }
}

- (void)stopListening {
    if (!self.isListening) return;
    self.isListening = NO;
    if (self.remotePeripheral) {
        [self.centralManager cancelPeripheralConnection:self.remotePeripheral];
        self.remotePeripheral = nil;
    }
    [self notifyStatus:@"已停止" connected:NO];
}

#pragma mark - CoreBluetooth (Chromecast Remote 1812 / 2A4D)

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (!self.isListening) return;
    if (central.state == CBManagerStatePoweredOn) {
        [self connectPairedChromecastRemote];
    } else {
        [self notifyStatus:@"请先打开手机蓝牙" connected:NO];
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
    for (CBPeripheral *p in connected) {
        if (p.name && ([p.name rangeOfString:@"Chromecast" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                       [p.name rangeOfString:@"Remote" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            self.remotePeripheral = p;
            p.delegate = self;
            [self.centralManager connectPeripheral:p options:nil];
            return;
        }
    }
    [self notifyStatus:@"未检测到已连接的 Chromecast Remote（请在系统蓝牙里先连接）" connected:NO];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    [peripheral discoverServices:@[[CBUUID UUIDWithString:@"1812"]]];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (!self.isListening) return;
    [self notifyStatus:@"遥控器已断开，等待重连…" connected:NO];
    [self.centralManager connectPeripheral:peripheral options:nil];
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
            [self notifyStatus:@"运行中 · 谷歌遥控器已连接，可切去抖音或小说" connected:YES];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    NSData *d = characteristic.value;
    if (!d || d.length == 0) return;
    uint8_t code = ((const uint8_t *)d.bytes)[0];
    if (code == 0x00) return; // Key release

    HIDKeyCallback cb = self.onKeyDown;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(code);
        });
    }
}

#pragma mark - Touch Injection (AXPIEventSender Normalized 0~1)

- (void)sendTouchPhase:(unsigned int)handType nx:(double)nx ny:(double)ny {
    if (!self.axpiEventSender || !self.axEventRepClass) return;
    SEL factorySel = NSSelectorFromString(@"touchRepresentationWithHandType:location:");
    SEL sendSel = NSSelectorFromString(@"sendEventRepresentation:");
    if (![self.axEventRepClass respondsToSelector:factorySel] ||
        ![self.axpiEventSender respondsToSelector:sendSel]) {
        return;
    }

    @try {
        id rep = ((id (*)(id, SEL, unsigned int, CGPoint))objc_msgSend)(
            self.axEventRepClass, factorySel, handType, CGPointMake(nx, ny));
        if (!rep) return;

        SEL genSel = NSSelectorFromString(@"setIsGeneratedEvent:");
        if ([rep respondsToSelector:genSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, genSel, YES);
        }
        SEL hidTimeSel = NSSelectorFromString(@"setUseOriginalHIDTime:");
        if ([rep respondsToSelector:hidTimeSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(rep, hidTimeSel, YES);
        }

        ((void (*)(id, SEL, id))objc_msgSend)(self.axpiEventSender, sendSel, rep);
    } @catch (NSException *ex) {
        // Ignore transient IPC exceptions safely
    }
}

- (void)tapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        [self sendTouchPhase:kAXHandTouchDown nx:nx ny:ny];
        usleep(38000);
        [self sendTouchPhase:kAXHandTouchLift nx:nx ny:ny];
    });
}

- (void)doubleTapAtNormalizedX:(double)nx y:(double)ny {
    dispatch_async(_touchQueue, ^{
        for (int i = 0; i < 2; i++) {
            [self sendTouchPhase:kAXHandTouchDown nx:nx ny:ny];
            usleep(32000);
            [self sendTouchPhase:kAXHandTouchLift nx:nx ny:ny];
            if (i == 0) usleep(75000);
        }
    });
}

- (void)swipeFromX:(double)startX
                 y:(double)startY
               toX:(double)endX
                 y:(double)endY
          duration:(double)durationSec {
    dispatch_async(_touchQueue, ^{
        int steps = 16;
        useconds_t stepDelay = (useconds_t)((durationSec / steps) * 1000000.0);
        if (stepDelay < 5000) stepDelay = 5000;

        [self sendTouchPhase:kAXHandTouchDown nx:startX ny:startY];
        usleep(stepDelay);
        for (int i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            double eased = 1.0 - (1.0 - t) * (1.0 - t);
            double cx = startX + (endX - startX) * eased;
            double cy = startY + (endY - startY) * eased;
            [self sendTouchPhase:kAXHandTouchMove nx:cx ny:cy];
            usleep(stepDelay);
        }
        [self sendTouchPhase:kAXHandTouchLift nx:endX ny:endY];
    });
}

@end
