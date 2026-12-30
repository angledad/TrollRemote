#import "RootViewController.h"
#import "HIDBridge.h"
#import "KeepAliveManager.h"

static NSString *const kPrefEdgeMargin    = @"TrollRemote_EdgeMargin";
static NSString *const kPrefSwipeDuration = @"TrollRemote_SwipeDuration";

@interface RootViewController ()
@property (nonatomic, assign) BOOL serviceRunning;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, assign) double edgeMargin;
@property (nonatomic, assign) double swipeDuration;
@property (nonatomic, assign) NSTimeInterval lastEventTimestamp;
@property (nonatomic, strong) NSMutableArray<NSString *> *logs;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, NSString *> *> *keyMapRows;
@end

@implementation RootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"遥控助手";

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    double savedEdge = [ud doubleForKey:kPrefEdgeMargin];
    double savedSwipe = [ud doubleForKey:kPrefSwipeDuration];
    self.edgeMargin = (savedEdge >= 0.05 && savedEdge <= 0.30) ? savedEdge : 0.12;
    self.swipeDuration = (savedSwipe >= 0.08 && savedSwipe <= 0.35) ? savedSwipe : 0.16;

    self.statusText = @"未启动（打开开关后即可切去抖音或小说）";
    self.logs = [NSMutableArray array];

    self.timeFormatter = [[NSDateFormatter alloc] init];
    self.timeFormatter.dateFormat = @"HH:mm:ss";

    self.keyMapRows = @[
        @{@"key": @"方向 ↑ / ↓",  @"desc": @"刷抖音 上一条 / 下一条视频"},
        @{@"key": @"方向 ← / →",  @"desc": @"看小说 上一页 / 下一页"},
        @{@"key": @"中间确认 OK", @"desc": @"点中央（暂停 / 呼出阅读菜单）"},
        @{@"key": @"返回 / YT",   @"desc": @"双击屏幕中央（抖音点赞）"},
        @{@"key": @"侧边 音量+/-", @"desc": @"调节系统音量（每次 ±5%）"},
        @{@"key": @"静音键",      @"desc": @"一键静音 / 恢复原音量"},
    ];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"清空"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(clearLogsTapped)];

    __weak typeof(self) weakSelf = self;
    [HIDBridge shared].onKeyDown = ^(uint8_t keyCode) {
        [weakSelf handleRemoteKeyCode:keyCode];
    };
    [HIDBridge shared].onStatusChanged = ^(NSString *status, BOOL connected) {
        weakSelf.statusText = status;
        [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                          withRowAnimation:UITableViewRowAnimationNone];
    };
}

#pragma mark - Controls

- (void)serviceSwitchChanged:(UISwitch *)sender {
    if (sender.isOn) {
        self.serviceRunning = YES;
        [[KeepAliveManager shared] start];
        [[HIDBridge shared] startListening];
    } else {
        self.serviceRunning = NO;
        [[HIDBridge shared] stopListening];
        [[KeepAliveManager shared] stop];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                  withRowAnimation:UITableViewRowAnimationNone];
}

- (void)edgeSliderChanged:(UISlider *)slider {
    self.edgeMargin = (double)slider.value;
    [[NSUserDefaults standardUserDefaults] setDouble:self.edgeMargin forKey:kPrefEdgeMargin];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"小说翻页距边缘：%d%%", (int)(self.edgeMargin * 100)];
    }
}

- (void)swipeSliderChanged:(UISlider *)slider {
    self.swipeDuration = (double)slider.value;
    [[NSUserDefaults standardUserDefaults] setDouble:self.swipeDuration forKey:kPrefSwipeDuration];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:2]];
    if (cell) {
        cell.textLabel.text = [NSString stringWithFormat:@"抖音滑屏耗时：%.2fs", self.swipeDuration];
    }
}

- (void)clearLogsTapped {
    [self.logs removeAllObjects];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                  withRowAnimation:UITableViewRowAnimationAutomatic];
}

#pragma mark - Remote Key Dispatch

- (void)handleRemoteKeyCode:(uint8_t)code {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastEventTimestamp < 0.10) return;
    self.lastEventTimestamp = now;

    HIDBridge *hid = [HIDBridge shared];
    NSString *logText = nil;

    switch (code) {
        case 0x03: // Up
            [hid swipeFromX:0.50 y:0.24 toX:0.50 y:0.80 duration:self.swipeDuration];
            logText = @"上 ↑ → 抖音上一条";
            break;
        case 0x04: // Down
            [hid swipeFromX:0.50 y:0.78 toX:0.50 y:0.22 duration:self.swipeDuration];
            logText = @"下 ↓ → 抖音下一条";
            break;
        case 0x05: // Left
            [hid tapAtNormalizedX:self.edgeMargin y:0.50];
            logText = @"左 ← → 小说上一页";
            break;
        case 0x06: // Right
            [hid tapAtNormalizedX:(1.0 - self.edgeMargin) y:0.50];
            logText = @"右 → → 小说下一页";
            break;
        case 0x07: // OK
            [hid tapAtNormalizedX:0.50 y:0.50];
            logText = @"确认 OK → 暂停 / 菜单";
            break;
        case 0x0B: // Back
        case 0x0E: // YouTube
            [hid doubleTapAtNormalizedX:0.50 y:0.48];
            logText = (code == 0x0B) ? @"返回 → 双击点赞" : @"YouTube → 双击点赞";
            break;
        case 0x0C: { // Side Volume Up (+5%)
            float v = [hid adjustMediaVolumeBy:0.05f];
            logText = [NSString stringWithFormat:@"音量 + → %d%%", (int)roundf(v * 100.0f)];
            break;
        }
        case 0x0D: { // Side Volume Down (-5%)
            float v = [hid adjustMediaVolumeBy:-0.05f];
            logText = [NSString stringWithFormat:@"音量 - → %d%%", (int)roundf(v * 100.0f)];
            break;
        }
        case 0x08: { // Mute toggle
            float v = [hid toggleMuteMediaVolume];
            logText = (v < 0.01f) ? @"静音 → 已静音 (0%)" : [NSString stringWithFormat:@"静音 → 已恢复 (%d%%)", (int)roundf(v * 100.0f)];
            break;
        }
        default:
            return;
    }

    if (logText) {
        [self appendLog:logText];
    }
}

- (void)appendLog:(NSString *)text {
    NSString *ts = [self.timeFormatter stringFromDate:[NSDate date]];
    [self.logs insertObject:[NSString stringWithFormat:@"[%@] %@", ts, text] atIndex:0];
    if (self.logs.count > 12) {
        [self.logs removeLastObject];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                  withRowAnimation:UITableViewRowAnimationNone];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 1;
        case 1: return self.keyMapRows.count;
        case 2: return 2;
        case 3: return MAX((NSInteger)self.logs.count, 1);
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"后台遥控";
        case 1: return @"谷歌遥控器键位（免切换模式）";
        case 2: return @"手感微调";
        case 3: return @"最近触发记录";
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
        cell.textLabel.text = @"开启后台遥控";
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
        cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
        cell.detailTextLabel.text = item[@"desc"];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
        cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
        return cell;
    }

    if (indexPath.section == 2) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 140, 30)];
        if (indexPath.row == 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"小说翻页距边缘：%d%%", (int)(self.edgeMargin * 100)];
            slider.minimumValue = 0.05f;
            slider.maximumValue = 0.30f;
            slider.value = (float)self.edgeMargin;
            [slider addTarget:self action:@selector(edgeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        } else {
            cell.textLabel.text = [NSString stringWithFormat:@"抖音滑屏耗时：%.2fs", self.swipeDuration];
            slider.minimumValue = 0.08f;
            slider.maximumValue = 0.35f;
            slider.value = (float)self.swipeDuration;
            [slider addTarget:self action:@selector(swipeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        }
        cell.accessoryView = slider;
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    if (self.logs.count == 0) {
        cell.textLabel.text = @"暂无记录";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.font = [UIFont systemFontOfSize:13];
    } else {
        cell.textLabel.text = self.logs[indexPath.row];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    }
    return cell;
}

@end
