// 小秋 · 注入 Terminus 壳的动态库入口
#import <UIKit/UIKit.h>
#import "HUDRootViewController.h"
#import "Memory.h"

static UIWindow *xq_hud_window = nil;

static void xq_mount_hud(void) {
    if (xq_hud_window) return;
    xq_hud_window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    xq_hud_window.windowLevel = UIWindowLevelAlert + 100.0;
    xq_hud_window.backgroundColor = UIColor.clearColor;
    HUDRootViewController *hud = [[HUDRootViewController alloc] init];
    hud.view.backgroundColor = UIColor.clearColor;
    xq_hud_window.rootViewController = hud;
    [xq_hud_window makeKeyAndVisible];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        小秋确保内核就绪();
        NSLog(@"[小秋] kernel=%d task_port=0x%x slide=0x%llx",
              xq_kernel_ready, (unsigned)任务端口, (unsigned long long)xq_slide);
    });
}

__attribute__((constructor)) static void xq_entry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        xq_mount_hud();
    });
}
