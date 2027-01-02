#import <UIKit/UIKit.h>
#import <sys/sysctl.h>
#import <mach/mach.h>
#import "kexploit/kernel_session.h"
#import "CMIKeepAlive.h"
#import "SBOOverlayController.h"
#import "SBOSharedMemory.h"
#import "CMITaskPort.h"
#import "CMIVMWrapper.h"
#import "CMIDylibEnumerator.h"

#pragma mark - 小秋全局状态

static BOOL xq_menuOpen = YES;
static BOOL xq_overlayRunning = NO;
static BOOL xq_kernelReady = NO;
static BOOL xq_sw[9] = { YES, YES, YES, YES, YES, YES, YES, YES, NO };
static CGPoint xq_btn = {18, 96};
static NSString *xq_status = @"等待初始化内核";
static SBOOverlayController *xq_ov = nil;

static const char *xq_itemName(int i) {
    switch (i) {
        case 0: return "显示玩家";
        case 1: return "显示人机";
        case 2: return "骨骼线";
        case 3: return "名字";
        case 4: return "血条";
        case 5: return "屏外距离";
        case 6: return "物资/盒子";
        case 7: return "顶部人数";
        case 8: return "无后坐";
        default: return "";
    }
}

static pid_t xq_findGamePid(void) {
    return CMITaskPortFindPIDByName(@"ShadowTrackerExt");
}

static void xq_launchGame(void) {
    Class ws = NSClassFromString(@"LSApplicationWorkspace");
    if (!ws) return;
    id shared = [ws performSelector:@selector(defaultWorkspace)];
    if (!shared) return;
    SEL sel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if ([shared respondsToSelector:sel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(shared, sel, @"com.tencent.tmgp.pubgmhd");
    }
}

static void xq_pushMenu(SBODrawCmd *cmds, uint32_t *n, CGSize c) {
    uint32_t cyan = 0x00D6C2FFu;
    uint32_t dark = 0x101820E8u;
    uint32_t white = 0xFFFFFFFFu;
    uint32_t green = 0x34C759FFu;
    uint32_t gray = 0x9AA5B1FFu;

    SBOPushFillRect(cmds, n, xq_btn.x, xq_btn.y, 66, 34, dark);
    SBOPushBox(cmds, n, xq_btn.x, xq_btn.y, 66, 34, cyan, 1.5f);
    SBOPushText(cmds, n, xq_btn.x + 15, xq_btn.y + 5, 17, white, "\xe5\xb0\x8f\xe7\xa7\x8b");

    if (!xq_menuOpen) return;

    float mx = xq_btn.x;
    float my = xq_btn.y + 42;
    float mw = 192, mh = 44 + 9 * 32 + 34;
    SBOPushFillRect(cmds, n, mx, my, mw, mh, dark);
    SBOPushBox(cmds, n, mx, my, mw, mh, cyan, 1.2f);
    SBOPushText(cmds, n, mx + 10, my + 7, 16, cyan, "\xe5\xb0\x8f\xe7\xa7\x8b\xe8\x8f\x9c\xe5\x8d\x95");

    char line[96];
    for (int i = 0; i < 9; i++) {
        float y = my + 40 + i * 32;
        SBOPushFillRect(cmds, n, mx + 10, y + 4, 24, 20, xq_sw[i] ? 0x00D6C2FFu : 0x3A4450FFu);
        if (xq_sw[i]) SBOPushText(cmds, n, mx + 14, y + 5, 13, dark, "\xe2\x9c\x93");
        snprintf(line, sizeof(line), "%s", xq_itemName(i));
        SBOPushText(cmds, n, mx + 44, y + 5, 14, xq_sw[i] ? white : gray, line);
    }
    float by = my + 40 + 9 * 32 + 8;
    SBOPushFillRect(cmds, n, mx + 10, by, mw - 20, 26, 0x00B78BFFu);
    SBOPushText(cmds, n, mx + 30, by + 4, 14, white, "\xe4\xb8\x80\xe9\x94\xae\xe5\x90\xaf\xe5\x8a\xa8\xe6\xb8\xb8\xe6\x88\x8f");

    pid_t pid = xq_findGamePid();
    snprintf(line, sizeof(line), "KRW:%s GAME:%d", xq_kernelReady ? "ON" : "OFF", (int)pid);
    SBOPushText(cmds, n, 12, 12, 13, xq_kernelReady ? green : gray, line);
    (void)c;
}

#pragma mark - 前台可交互悬浮菜单

@interface XQMenuView : UIView
@property (nonatomic, copy) void (^onLaunch)(void);
@end

@implementation XQMenuView {
    UIButton *_btn;
    UIView *_panel;
    UILabel *_statusLabel;
    NSArray<UIButton *> *_switches;
    BOOL _open;
    CGPoint _last;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        _open = YES;
        _btn = [UIButton buttonWithType:UIButtonTypeCustom];
        _btn.frame = CGRectMake(18, 96, 66, 34);
        _btn.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.13 alpha:0.92];
        _btn.layer.cornerRadius = 8;
        _btn.layer.borderColor = [UIColor colorWithRed:0.0 green:0.84 blue:0.76 alpha:1].CGColor;
        _btn.layer.borderWidth = 1.5;
        [_btn setTitle:@"小秋" forState:UIControlStateNormal];
        [_btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [_btn.titleLabel setFont:[UIFont boldSystemFontOfSize:16]];
        [self addSubview:_btn];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
        [_btn addGestureRecognizer:pan];
        [_btn addTarget:self action:@selector(onTapBtn) forControlEvents:UIControlEventTouchUpInside];

        _panel = [[UIView alloc] initWithFrame:CGRectMake(18, 138, 200, 44 + 9 * 36 + 62)];
        _panel.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.13 alpha:0.94];
        _panel.layer.cornerRadius = 10;
        _panel.layer.borderColor = [UIColor colorWithRed:0.0 green:0.84 blue:0.76 alpha:1].CGColor;
        _panel.layer.borderWidth = 1.2;
        [self addSubview:_panel];

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, 180, 26)];
        title.text = @"小秋菜单";
        title.textColor = [UIColor colorWithRed:0.0 green:0.84 blue:0.76 alpha:1];
        title.font = [UIFont boldSystemFontOfSize:16];
        [_panel addSubview:title];

        NSMutableArray *arr = [NSMutableArray array];
        for (int i = 0; i < 9; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.frame = CGRectMake(10, 40 + i * 36, 180, 30);
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
            b.titleEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 0);
            b.titleLabel.font = [UIFont systemFontOfSize:14];
            b.tag = i;
            [b setTitle:[NSString stringWithUTF8String:xq_itemName(i)] forState:UIControlStateNormal];
            [b addTarget:self action:@selector(onSwitch:) forControlEvents:UIControlEventTouchUpInside];
            [_panel addSubview:b];
            [arr addObject:b];
        }
        _switches = arr;

        UIButton *go = [UIButton buttonWithType:UIButtonTypeCustom];
        go.frame = CGRectMake(10, 40 + 9 * 36 + 8, 180, 34);
        go.backgroundColor = [UIColor colorWithRed:0.0 green:0.72 blue:0.55 alpha:1];
        go.layer.cornerRadius = 6;
        [go setTitle:@"一键启动和平精英" forState:UIControlStateNormal];
        [go setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        go.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [go addTarget:self action:@selector(onLaunchTapped) forControlEvents:UIControlEventTouchUpInside];
        [_panel addSubview:go];

        _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 40 + 9 * 36 + 46, 180, 15)];
        _statusLabel.font = [UIFont systemFontOfSize:10];
        _statusLabel.textColor = [UIColor lightGrayColor];
        [_panel addSubview:_statusLabel];

        [self refreshUI];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(refreshUI)
                                                     name:@"XQStatusChanged"
                                                   object:nil];
    }
    return self;
}

- (void)refreshUI {
    _panel.hidden = !_open;
    for (int i = 0; i < 9; i++) {
        UIButton *b = _switches[i];
        [b setTitleColor:xq_sw[i] ? [UIColor whiteColor] : [UIColor grayColor] forState:UIControlStateNormal];
        [b setTitle:[NSString stringWithFormat:@"%@ %s", xq_sw[i] ? @"●" : @"○", xq_itemName(i)]
           forState:UIControlStateNormal];
    }
    _statusLabel.text = xq_status;
}

- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint p = [g translationInView:self];
    if (g.state == UIGestureRecognizerStateBegan) _last = _btn.center;
    _btn.center = CGPointMake(_last.x + p.x, _last.y + p.y);
    _panel.frame = CGRectMake(_btn.frame.origin.x, _btn.frame.origin.y + 42, _panel.frame.size.width, _panel.frame.size.height);
    xq_btn = _btn.frame.origin;
    if (g.state == UIGestureRecognizerStateEnded) {
        xq_menuOpen = !xq_menuOpen;
        [self refreshUI];
    }
}

- (void)onTapBtn {
    xq_menuOpen = !xq_menuOpen;
    [self refreshUI];
}

- (void)onSwitch:(UIButton *)b {
    int i = (int)b.tag;
    if (i >= 0 && i < 9) {
        xq_sw[i] = !xq_sw[i];
        [self refreshUI];
    }
}

- (void)onLaunchTapped {
    if (self.onLaunch) self.onLaunch();
}
@end

#pragma mark - 生命周期与启动流程

@interface XQSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation XQSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions API_AVAILABLE(ios(13.0)) {
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    XQMenuView *menu = [[XQMenuView alloc] initWithFrame:ws.coordinateBounds];
    __weak typeof(self) weakSelf = self;
    menu.onLaunch = ^{
        [weakSelf startAll];
    };
    self.window.rootViewController = [UIViewController new];
    [self.window.rootViewController.view addSubview:menu];
    self.window.backgroundColor = [UIColor clearColor];
    [self.window makeKeyAndVisible];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self startAll];
    });
}

- (void)updateStatus:(NSString *)s {
    xq_status = s;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"XQStatusChanged" object:nil];
    });
}

- (void)startAll {
    if (!xq_kernelReady) {
        [self updateStatus:@"初始化内核中..."];
        int rc = kernel_session_start();
        xq_kernelReady = (rc == 0 && kernel_session_ready());
        NSLog(@"[小秋] kernel_session_start rc=%d ready=%d base=0x%llx", rc, xq_kernelReady, g_kernel_base);
        if (!xq_kernelReady) {
            [self updateStatus:[NSString stringWithFormat:@"内核初始化失败 rc=%d", rc]];
            return;
        }
        [CMIKeepAlive setEnabled:YES];
        [self updateStatus:@"内核就绪，启动悬浮窗"];
    }
    if (!xq_overlayRunning) {
        NSError *err = nil;
        xq_ov = [SBOOverlayController sharedController];
        [xq_ov startSessionWithError:&err];
        xq_overlayRunning = xq_ov.isActive;
        NSLog(@"[小秋] overlay=%@ err=%@", xq_overlayRunning ? @"ON" : @"OFF", err.localizedDescription);
        if (!xq_overlayRunning) {
            [self updateStatus:@"跨 App 悬浮窗启动失败"];
            return;
        }
        [self updateStatus:@"悬浮窗已就绪，启动和平精英"];
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:1.0/30.0 repeats:YES block:^(NSTimer *t) {
                NSError *e = nil;
                [xq_ov clearAll];
                SBODrawCmd cmds[128]; uint32_t n = 0;
                xq_pushMenu(cmds, &n, xq_ov.activeScreenSize);
                [xq_ov submitCommands:cmds count:n error:&e];
            }];
        });
    }
    xq_launchGame();
    [self updateStatus:[NSString stringWithFormat:@"已拉起游戏 pid=%d", (int)xq_findGamePid()]];
}

- (void)sceneDidDisconnect:(UIScene *)scene API_AVAILABLE(ios(13.0)) {
    [[SBOOverlayController sharedController] stopSession];
    kernel_session_shutdown();
}
@end

@interface XQAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation XQAppDelegate
- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
    options:(UISceneConnectionOptions *)options API_AVAILABLE(ios(13.0)) {
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = XQSceneDelegate.class;
    return cfg;
}
- (void)applicationWillTerminate:(UIApplication *)application {
    [[SBOOverlayController sharedController] stopSession];
    kernel_session_shutdown();
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(XQAppDelegate.class));
    }
}
