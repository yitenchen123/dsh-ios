/*
 * DSHAppDelegate — 原生 DSH App 入口（Scene 生命周期）。
 *
 * 主界面 = 原生会话列表（DSHSessionListVC），完全复刻 DSH 官方 Web UI。
 * token/port 从 daemon 状态文件读，App 启动后台拉起 daemon。
 * 设置页保留「网页版」入口（内嵌 Gecko 优先，Safari 兜底）。
 *
 * 为什么改为 SceneDelegate：内嵌 Gecko 可用时，Gecko 的 XRE_main 会自己
 * 调 UIApplicationMain 并使用它自己的 AppShellDelegate —— 我们的
 * DSHAppDelegate 不会被当作 delegate。窗口与界面必须由 Info.plist 的
 * UIApplicationSceneManifest 实例化的 DSHSceneDelegate 提供（与
 * twoyears666/dsh-ios 的 embed-kit 契约一致）。
 *
 * 灵动岛进度：前台从 8091 /progress 轮询，写 App Group 快照 + 调 Swift
 * DSHLiveBridge 启停 Live Activity。Swift 侧仅在 CI 编译时存在，本地
 * clang 交叉编译用 __has_include 保护（本地不编 Swift）。
 */
#import "DSHAppDelegate.h"
#import "DSHSessionListVC.h"
#import "DSHTransport.h"
#import "DSHAppGroupStore.h"

#if __has_include("DSHNativeApp-Swift.h")
#import "DSHNativeApp-Swift.h"
#define DSH_HAS_SWIFT 1
#endif

@implementation DSHAppDelegate

- (BOOL)application:(UIApplication *)application
didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // 有 scene manifest 时窗口/界面由 DSHSceneDelegate 提供。
    return YES;
}

- (void)applicationWillTerminate:(UIApplication *)application {
    // SceneDelegate 自己管理计时器。
}

@end

#pragma mark - SceneDelegate

@interface DSHSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) NSTimer *progressTimer;
@property (nonatomic, assign) NSInteger lastSeq;
@end

@implementation DSHSceneDelegate

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *ws = (UIWindowScene *)scene;

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:ws];
    window.tintColor = [UIColor colorWithRed:65/255.0 green:118/255.0 blue:230/255.0 alpha:1.0];

    DSHSessionListVC *list = [[DSHSessionListVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:list];
    nav.navigationBar.barStyle = UIBarStyleBlack;
    nav.navigationBar.prefersLargeTitles = YES;
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    self.window = window;

    [[DSHTransport shared] ensureDaemonInBackground];
    [self startProgressPolling];
    NSLog(@"[dsh] SceneDelegate 已连接，窗口已显示");
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    // 从后台回来：进度轮询若被系统暂停，重新挂上。
    if (self.progressTimer == nil) [self startProgressPolling];
}

// 轮询手机操控进度 → App Group 快照 + Live Activity。
- (void)startProgressPolling {
    if (self.progressTimer != nil) return;
    self.progressTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self
        selector:@selector(pollProgress) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.progressTimer forMode:NSRunLoopCommonModes];
}

- (void)pollProgress {
    NSURL *u = [NSURL URLWithString:@"http://127.0.0.1:8091/progress?since=0"];
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) return;
        NSDictionary *top = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *s = top[@"snapshot"] ?: top;
        if (![s isKindOfClass:[NSDictionary class]]) return;
        NSString *state = s[@"state"] ?: @"idle";
        NSString *verb = s[@"verb"] ?: @"执行中";
        NSString *detail = s[@"detail"] ?: @"";
        NSInteger step = [s[@"step"] respondsToSelector:@selector(integerValue)] ? [s[@"step"] integerValue] : 0;
        NSInteger total = [s[@"total"] respondsToSelector:@selector(integerValue)] ? [s[@"total"] integerValue] : 0;

        NSDictionary *snap = @{
            @"verb": verb, @"detail": detail, @"step": @(step), @"total": @(total),
            @"state": state, @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
        };
        [DSHAppGroupStore writeSnapshot:snap];

        BOOL running = [state isEqualToString:@"running"] || [state isEqualToString:@"thinking"] || [state isEqualToString:@"paused"];
        dispatch_async(dispatch_get_main_queue(), ^{
#ifdef DSH_HAS_SWIFT
            if (running) {
                [[DSHLiveBridge shared] startOrUpdateWithTitle:@"DSH 手机操控" verb:verb detail:detail
                                                          step:step total:total state:state];
            } else {
                [[DSHLiveBridge shared] endWithVerb:verb detail:detail step:step total:total state:state];
            }
#endif
        });
    }] resume];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    [self.progressTimer invalidate];
    self.progressTimer = nil;
}

@end
