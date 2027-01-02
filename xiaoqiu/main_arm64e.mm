#import <UIKit/UIKit.h>
#import "kexploit/kernel_session.h"
#import "CMIKeepAlive.h"
#import "SBOOverlayController.h"
#import "SBOSharedMemory.h"
#import "CMITaskPort.h"
#import "CMIVMWrapper.h"
#import "CMIDylibEnumerator.h"

@interface XQSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation XQSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions API_AVAILABLE(ios(13.0)) {
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.window.rootViewController = [UIViewController new];
    self.window.backgroundColor = [UIColor clearColor];
    [self.window makeKeyAndVisible];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int rc = kernel_session_start();
        NSLog(@"[小秋] kernel_session_start rc=%d ready=%d", rc, kernel_session_ready());
        if (rc != 0 || !kernel_session_ready()) return;
        [[CMIKeepAlive sharedInstance] start];
        NSError *err = nil;
        SBOOverlayController *ov = [SBOOverlayController sharedController];
        [ov startSessionWithError:&err];
        NSLog(@"[小秋] overlay=%@ err=%@", ov.isActive ? @"ON" : @"OFF", err.localizedDescription);
        if (!ov.isActive) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:1.0/30.0 repeats:YES block:^(NSTimer *t) {
                NSError *e = nil;
                [ov clearAll];
                CGSize c = ov.activeScreenSize;
                SBODrawCmd cmds[64]; uint32_t n = 0;
                SBOPushText(cmds, &n, 12, 60, 18, 0x00D6C2FFu, "小秋");
                SBOPushBox(cmds, &n, 40, 100, c.width - 80, c.height - 200, 0x34C759FFu, 2.0f);
                [ov submitCommands:cmds count:n error:&e];
            }];
        });
    });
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
