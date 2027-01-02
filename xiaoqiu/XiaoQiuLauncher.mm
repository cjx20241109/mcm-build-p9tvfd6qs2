// 小秋 · 一键启动器界面
// 自动初始化内核 → 自动检测/拉起和平精英 → 自动进入悬浮窗绘制
#import "XiaoQiuLauncher.h"
#import "HUDRootViewController.h"
#import "Memory.h"
#import <objc/runtime.h>

@interface XiaoQiuLauncher ()
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UILabel *kernelLabel;
@property (nonatomic, strong) UILabel *gameLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *startButton;
@property (nonatomic, strong) UIButton *hudButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, assign) BOOL autoStarted;
@end

@implementation XiaoQiuLauncher

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.11 alpha:1.0];

    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;

    CAGradientLayer *grad = [CAGradientLayer layer];
    grad.frame = self.view.bounds;
    grad.colors = @[(id)[UIColor colorWithRed:0.04 green:0.10 blue:0.14 alpha:1].CGColor,
                    (id)[UIColor colorWithRed:0.06 green:0.08 blue:0.11 alpha:1].CGColor];
    [self.view.layer insertSublayer:grad atIndex:0];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, h * 0.16, w, 70)];
    self.titleLabel.text = @"小秋";
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.textColor = [UIColor colorWithRed:0.0 green:0.84 blue:0.76 alpha:1.0];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:46];
    [self.view addSubview:self.titleLabel];

    self.subLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, h * 0.16 + 76, w, 28)];
    self.subLabel.text = @"iOS 27 内核悬浮窗 · 一键启动";
    self.subLabel.textAlignment = NSTextAlignmentCenter;
    self.subLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1];
    self.subLabel.font = [UIFont systemFontOfSize:14];
    [self.view addSubview:self.subLabel];

    CGFloat cardX = 28;
    CGFloat cardW = w - 56;
    CGFloat cardY = h * 0.33;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(cardX, cardY, cardW, 150)];
    card.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    card.layer.cornerRadius = 16;
    card.layer.borderWidth = 1;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    [self.view addSubview:card];

    self.kernelLabel = [[UILabel alloc] initWithFrame:CGRectMake(18, 16, cardW - 36, 32)];
    self.kernelLabel.text = @"内核：初始化中…";
    self.kernelLabel.textColor = [UIColor colorWithWhite:0.9 alpha:1];
    self.kernelLabel.font = [UIFont systemFontOfSize:15];
    [card addSubview:self.kernelLabel];

    self.gameLabel = [[UILabel alloc] initWithFrame:CGRectMake(18, 56, cardW - 36, 32)];
    self.gameLabel.text = @"游戏：检测中…";
    self.gameLabel.textColor = [UIColor colorWithWhite:0.9 alpha:1];
    self.gameLabel.font = [UIFont systemFontOfSize:15];
    [card addSubview:self.gameLabel];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(18, 98, cardW - 36, 40)];
    self.statusLabel.text = @"正在读取内核偏移 profile…";
    self.statusLabel.textColor = [UIColor colorWithRed:0.0 green:0.84 blue:0.76 alpha:1];
    self.statusLabel.font = [UIFont systemFontOfSize:13];
    self.statusLabel.numberOfLines = 2;
    [card addSubview:self.statusLabel];

    self.startButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.startButton.frame = CGRectMake(cardX, cardY + 178, cardW, 54);
    self.startButton.backgroundColor = [UIColor colorWithRed:0.0 green:0.72 blue:0.66 alpha:1];
    self.startButton.layer.cornerRadius = 14;
    [self.startButton setTitle:@"一键启动和平精英" forState:UIControlStateNormal];
    [self.startButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.startButton.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [self.startButton addTarget:self action:@selector(一键启动) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.startButton];

    self.hudButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.hudButton.frame = CGRectMake(cardX, cardY + 246, cardW, 48);
    self.hudButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.hudButton.layer.cornerRadius = 12;
    [self.hudButton setTitle:@"直接进入悬浮窗" forState:UIControlStateNormal];
    [self.hudButton setTitleColor:[UIColor colorWithWhite:0.9 alpha:1] forState:UIControlStateNormal];
    self.hudButton.titleLabel.font = [UIFont systemFontOfSize:15];
    [self.hudButton addTarget:self action:@selector(进入悬浮窗) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.hudButton];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.center = CGPointMake(w / 2, h * 0.88);
    [self.spinner startAnimating];
    [self.view addSubview:self.spinner];

    // 打开即自动跑完整流程
    [self performSelector:@selector(自动启动) withObject:nil afterDelay:0.3];
}

- (void)自动启动 {
    if (self.autoStarted) return;
    self.autoStarted = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        小秋确保内核就绪();
        BOOL kernelOK = xq_kernel_ready;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.kernelLabel.text = kernelOK
                ? [NSString stringWithFormat:@"内核：就绪 · %@ / %@", xq_machine, xq_osbuild]
                : [NSString stringWithFormat:@"内核：未就绪 · %@ / %@", xq_machine, xq_osbuild];
            self.kernelLabel.textColor = kernelOK
                ? [UIColor colorWithRed:0.0 green:0.9 blue:0.6 alpha:1]
                : [UIColor colorWithRed:1.0 green:0.5 blue:0.3 alpha:1];
        });
        if (!kernelOK) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSArray* lines = [xq_kernel_log componentsSeparatedByString:@"\n"];
                NSMutableArray* tail = [NSMutableArray array];
                for (NSString* line in lines) {
                    if (line.length) [tail addObject:line];
                }
                if (tail.count > 3) [tail removeObjectsInRange:NSMakeRange(0, tail.count - 3)];
                NSString* detail = [tail componentsJoinedByString:@" | "];
                self.statusLabel.text = detail.length
                    ? [NSString stringWithFormat:@"内核初始化失败：%@", detail]
                    : @"内核 profile 未加载，请确认系统为 iOS 27.0–27.2.1";
                self.statusLabel.numberOfLines = 4;
                self.statusLabel.font = [UIFont systemFontOfSize:11];
                self.autoStarted = NO;
            });
            return;
        }
        // 内核已就绪，直接拉起和平精英，游戏端口在游戏起来后再轮询
        [self 拉起游戏];
        [self performSelectorOnMainThread:@selector(等待游戏就绪) withObject:nil waitUntilDone:NO];
    });
}

- (void)拉起游戏 {
    // 优先用 LSApplicationWorkspace 按 BundleID 拉起，其次 URL scheme
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    id ws = [cls performSelector:NSSelectorFromString(@"defaultWorkspace")];
    if (ws && [ws respondsToSelector:NSSelectorFromString(@"openApplicationWithBundleID:")]) {
        BOOL ok = [(id)ws performSelector:NSSelectorFromString(@"openApplicationWithBundleID:")
                              withObject:@"com.tencent.tmgp.pubgmhd"] != nil;
        if (ok) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.statusLabel.text = @"已发送启动游戏请求，等待 ShadowTrackerExt…";
            });
            return;
        }
    }
    NSArray *schemes = @[@"tencentmobilegame://", @"pubgmhd://", @"qqgame://"];
    for (NSString *s in schemes) {
        NSURL *u = [NSURL URLWithString:s];
        if ([[UIApplication sharedApplication] canOpenURL:u]) {
            [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                self.statusLabel.text = @"已发送启动游戏请求，等待 ShadowTrackerExt…";
            });
            return;
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusLabel.text = @"未能自动拉起游戏，请手动打开和平精英后点「一键启动」";
    });
}

- (void)等待游戏就绪 {
    BOOL portOK = 小秋刷新游戏端口();
    pid_t pid = 获取进程ID(@"ShadowTrackerExt");
    long mod = (pid > 0 && portOK) ? 获取模块地址(pid, @"ShadowTrackerExtra") : -1;
    BOOL ready = (portOK && pid > 0 && mod > 0x100000000);
    self.gameLabel.text = ready
        ? [NSString stringWithFormat:@"游戏：已就绪 · ShadowTrackerExt (%d)", pid]
        : [NSString stringWithFormat:@"游戏：等待 ShadowTrackerExt… (%d) port=%@", pid, portOK ? @"OK" : @"-"];
    self.gameLabel.textColor = ready
        ? [UIColor colorWithRed:0.0 green:0.9 blue:0.6 alpha:1]
        : [UIColor colorWithWhite:0.9 alpha:1];
    if (ready) {
        self.statusLabel.text = @"内核与游戏均已就绪，正在进入悬浮窗…";
        self.statusLabel.numberOfLines = 2;
        [self performSelector:@selector(进入悬浮窗) withObject:nil afterDelay:0.6];
    } else {
        [self performSelector:@selector(等待游戏就绪) withObject:nil afterDelay:1.0];
    }
}

- (void)一键启动 {
    if (!xq_kernel_ready) 小秋重置内核初始化();
    self.autoStarted = NO;
    [self 自动启动];
}

- (void)进入悬浮窗 {
    HUDRootViewController *hud = [[HUDRootViewController alloc] init];
    hud.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:hud animated:NO completion:nil];
}

@end
