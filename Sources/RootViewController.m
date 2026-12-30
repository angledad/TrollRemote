#import "RootViewController.h"
#import "HIDBridge.h"
#import "KeepAliveManager.h"

@interface RootViewController ()
@property (nonatomic, assign) BOOL serviceRunning;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, assign) double edgeMargin;
@property (nonatomic, assign) double swipeDuration;
@property (nonatomic, assign) NSTimeInterval lastEventTimestamp;
@property (nonatomic, strong) NSMutableArray<NSString *> *logs;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, NSString *> *> *keyMapRows;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *testActions;
@end

@implementation RootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"遥控助手 v6";
    self.edgeMargin = 0.12;
    self.swipeDuration = 0.18;
    self.statusText = @"未启动（打开上方开关开始后台接管谷歌遥控器）";
    self.logs = [NSMutableArray array];

    self.timeFormatter = [[NSDateFormatter alloc] init];
    self.timeFormatter.dateFormat = @"HH:mm:ss";

    self.keyMapRows = @[
        @{@"key": @"方向 ↑ / ↓ (03/04)", @"desc": @"屏幕下滑 / 上滑（刷抖音切视频）"},
        @{@"key": @"方向 ← / → (05/06)", @"desc": @"点屏幕左 / 右侧（看小说翻页）"},
        @{@"key": @"中间 OK (07)",       @"desc": @"点屏幕中央（暂停 / 呼出菜单）"},
        @{@"key": @"返回/YT (0B/0E)",    @"desc": @"双击屏幕中央（抖音点赞）"},
    ];

    self.testActions = @[
        @{@"title": @"方案0：AXPIEventSender 点坐标上滑（并设为默认）",     @"tag": @(100)},
        @{@"title": @"方案1：AXPIEventSender 归一化上滑（并设为默认）",     @"tag": @(101)},
        @{@"title": @"方案2：AXPIFingerSender 坐标串上滑（并设为默认）",    @"tag": @(102)},
        @{@"title": @"方案3：AXPIFingerSender Model 上滑（并设为默认）",    @"tag": @(103)},
        @{@"title": @"测试点击左侧（小说上一页）",                          @"tag": @(3)},
        @{@"title": @"测试点击右侧（小说下一页）",                          @"tag": @(4)},
        @{@"title": @"测试双击中央（抖音点赞）",                            @"tag": @(6)},
    ];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"清空日志"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(clearLogsTapped)];

    __weak typeof(self) weakSelf = self;
    [HIDBridge shared].onKeyEvent = ^(uint32_t usagePage, uint32_t usage, BOOL isDown, NSString *source) {
        [weakSelf handleHIDKeyWithPage:usagePage usage:usage isDown:isDown source:source];
    };
    [HIDBridge shared].onDiagnosticLog = ^(NSString *message) {
        [weakSelf appendLog:message];
    };
}

#pragma mark - Service Control

- (void)serviceSwitchChanged:(UISwitch *)sender {
    if (sender.isOn) {
        NSString *errMsg = nil;
        BOOL ok = [[HIDBridge shared] startListeningWithError:&errMsg];
        if (ok) {
            [[KeepAliveManager shared] start];
            self.serviceRunning = YES;
            self.statusText = @"运行中 · 谷歌遥控器 BLE 直连 + 静音保活已开启";
            [self appendLog:@"服务已启动"];
        } else {
            self.serviceRunning = NO;
            sender.on = NO;
            self.statusText = errMsg ?: @"启动失败";
            [self appendLog:[NSString stringWithFormat:@"启动失败：%@", self.statusText]];
        }
    } else {
        [[HIDBridge shared] stopListening];
        [[KeepAliveManager shared] stop];
        self.serviceRunning = NO;
        self.statusText = @"已停止";
        [self appendLog:@"服务已停止"];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                  withRowAnimation:UITableViewRowAnimationNone];
}

- (void)edgeSliderChanged:(UISlider *)slider {
    self.edgeMargin = (double)slider.value;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"小说翻页点击距边缘：%d%%", (int)(self.edgeMargin * 100)];
    }
}

- (void)clearLogsTapped {
    [self.logs removeAllObjects];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:4]
                  withRowAnimation:UITableViewRowAnimationAutomatic];
}

#pragma mark - Actions

- (void)performActionTag:(NSInteger)tag {
    HIDBridge *hid = [HIDBridge shared];
    if (tag >= 100 && tag <= 103) {
        NSInteger mode = tag - 100;
        hid.touchMode = mode;
        [hid testSwipeWithMode:mode];
        return;
    }
    switch (tag) {
        case 1: [hid swipeFromX:0.50 y:0.24 toX:0.50 y:0.80 duration:self.swipeDuration]; break;
        case 2: [hid swipeFromX:0.50 y:0.78 toX:0.50 y:0.22 duration:self.swipeDuration]; break;
        case 3: [hid tapAtNormalizedX:self.edgeMargin y:0.50]; break;
        case 4: [hid tapAtNormalizedX:(1.0 - self.edgeMargin) y:0.50]; break;
        case 5: [hid tapAtNormalizedX:0.50 y:0.50]; break;
        case 6: [hid doubleTapAtNormalizedX:0.50 y:0.48]; break;
        default: break;
    }
}

- (void)handleHIDKeyWithPage:(uint32_t)page usage:(uint32_t)usage isDown:(BOOL)isDown source:(NSString *)source {
    if (!isDown) return;

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastEventTimestamp < 0.10) return;
    self.lastEventTimestamp = now;

    NSString *keyLabel = [NSString stringWithFormat:@"0x%02X", usage];
    NSString *actionDesc = @"暂未绑定动作";

    if (page == 0xCC) {
        switch (usage) {
            case 0x03:
                keyLabel = @"上 ↑";
                [self performActionTag:1];
                actionDesc = @"屏幕下滑（抖音上一条）";
                break;
            case 0x04:
                keyLabel = @"下 ↓";
                [self performActionTag:2];
                actionDesc = @"屏幕上滑（抖音下一条）";
                break;
            case 0x05:
                keyLabel = @"左 ←";
                [self performActionTag:3];
                actionDesc = @"点左侧（小说上一页）";
                break;
            case 0x06:
                keyLabel = @"右 →";
                [self performActionTag:4];
                actionDesc = @"点右侧（小说下一页）";
                break;
            case 0x07:
                keyLabel = @"中间 OK";
                [self performActionTag:5];
                actionDesc = @"点中央（暂停/呼出菜单）";
                break;
            case 0x0B:
                keyLabel = @"返回 ←";
                [self performActionTag:6];
                actionDesc = @"双击中央（抖音点赞）";
                break;
            case 0x0E:
                keyLabel = @"YouTube";
                [self performActionTag:6];
                actionDesc = @"双击中央（抖音点赞）";
                break;
            case 0x09: keyLabel = @"语音黑键"; break;
            case 0x0A: keyLabel = @"主页 ⌂"; break;
            case 0x08: keyLabel = @"静音"; break;
            case 0x0F: keyLabel = @"Netflix"; break;
            case 0x01: keyLabel = @"电源"; break;
            case 0x11: keyLabel = @"信号源"; break;
            default: break;
        }
    }

    [self appendLog:[NSString stringWithFormat:@"[遥控] %@ → %@", keyLabel, actionDesc]];
}

- (void)appendLog:(NSString *)text {
    NSString *ts = [self.timeFormatter stringFromDate:[NSDate date]];
    [self.logs insertObject:[NSString stringWithFormat:@"[%@] %@", ts, text] atIndex:0];
    if (self.logs.count > 40) {
        [self.logs removeLastObject];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:4]
                  withRowAnimation:UITableViewRowAnimationNone];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 1;
        case 1: return self.keyMapRows.count;
        case 2: return 1;
        case 3: return self.testActions.count;
        case 4: return MAX((NSInteger)self.logs.count, 1);
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"后台遥控服务";
        case 1: return @"已破译的谷歌遥控器键位";
        case 2: return @"触控区域微调";
        case 3: return @"触控引擎对比测试（点哪行会滚就选哪行）";
        case 4: return @"实时状态与按键日志";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return (section == 0) ? self.statusText : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"开启遥控后台服务";
        cell.textLabel.font = [UIFont boldSystemFontOfSize:16];
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = self.serviceRunning;
        [sw addTarget:self action:@selector(serviceSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    if (indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        NSDictionary *item = self.keyMapRows[indexPath.row];
        cell.textLabel.text = item[@"key"];
        cell.textLabel.font = [UIFont boldSystemFontOfSize:14];
        cell.detailTextLabel.text = item[@"desc"];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
        return cell;
    }

    if (indexPath.section == 2) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = [NSString stringWithFormat:@"小说翻页点击距边缘：%d%%", (int)(self.edgeMargin * 100)];
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 140, 30)];
        slider.minimumValue = 0.05f;
        slider.maximumValue = 0.30f;
        slider.value = (float)self.edgeMargin;
        [slider addTarget:self action:@selector(edgeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = slider;
        return cell;
    }

    if (indexPath.section == 3) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        NSDictionary *item = self.testActions[indexPath.row];
        cell.textLabel.text = item[@"title"];
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    if (self.logs.count == 0) {
        cell.textLabel.text = @"打开开关后，按谷歌遥控器按键将实时显示并触发操作";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.font = [UIFont systemFontOfSize:13];
    } else {
        cell.textLabel.text = self.logs[indexPath.row];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    }
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 3) {
        NSInteger tag = [self.testActions[indexPath.row][@"tag"] integerValue];
        [self performActionTag:tag];
        [self appendLog:[NSString stringWithFormat:@"执行：%@", self.testActions[indexPath.row][@"title"]]];
    }
}

@end
