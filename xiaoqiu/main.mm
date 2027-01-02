// 小秋 · iOS 27 内核悬浮窗入口
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "XiaoQiuLauncher.h"
#import "HUDRootViewController.h"
#import "Memory.h"

@interface XiaoQiuSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation XiaoQiuSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions API_AVAILABLE(ios(13.0)) {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.window.frame = ws.coordinateSpace.bounds;
    self.window.rootViewController = [[XiaoQiuLauncher alloc] init];
    [self.window makeKeyAndVisible];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        小秋确保内核就绪();
        NSLog(@"[小秋] kernel=%d machine=%@ build=%@ task_port=0x%x slide=0x%llx",
              xq_kernel_ready, xq_machine, xq_osbuild,
              (unsigned)任务端口, (unsigned long long)xq_slide);
    });
}
@end

@interface XiaoQiuDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation XiaoQiuDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
    options:(UISceneConnectionOptions *)options API_AVAILABLE(ios(13.0)) {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                          sessionRole:connectingSceneSession.role];
}
@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([XiaoQiuDelegate class]));
    }
}
