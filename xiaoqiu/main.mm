// 小秋 · iOS 27 内核悬浮窗入口
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "HUDRootViewController.h"
#import "Memory.h"

@interface XiaoQiuDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation XiaoQiuDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    HUDRootViewController *hud = [[HUDRootViewController alloc] init];
    hud.view.backgroundColor = UIColor.clearColor;
    self.window.rootViewController = hud;
    self.window.backgroundColor = UIColor.clearColor;
    [self.window makeKeyAndVisible];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        小秋确保内核就绪();
        NSLog(@"[小秋] kernel=%d task_port=0x%x slide=0x%llx",
              xq_kernel_ready, (unsigned)任务端口, (unsigned long long)xq_slide);
    });
    return YES;
}

@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([XiaoQiuDelegate class]));
    }
}
