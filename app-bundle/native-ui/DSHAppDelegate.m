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
#import <AVFoundation/AVFoundation.h>

// 用 ObjC runtime 调 Swift 的 DSHLiveBridge（@objc(DSHLiveBridge)）：
// 不依赖生成的 -Swift.h 头文件，也不会在无 Swift 的本地交叉编译档链接失败。
static void DSHLiveStart(NSString *title, NSString *verb, NSString *detail,
                         NSInteger step, NSInteger total, NSString *state) {
    Class cls = NSClassFromString(@"DSHLiveBridge");
    if (cls == nil) return;
    id shared = [cls performSelector:NSSelectorFromString(@"shared")];
    if (shared == nil) return;
    SEL sel = NSSelectorFromString(@"startOrUpdateWithTitle:verb:detail:step:total:state:");
    NSMethodSignature *sig = [shared methodSignatureForSelector:sel];
    if (sig == nil) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = shared; inv.selector = sel;
    NSInteger s = step, t = total;
    [inv setArgument:&title atIndex:2];
    [inv setArgument:&verb atIndex:3];
    [inv setArgument:&detail atIndex:4];
    [inv setArgument:&s atIndex:5];
    [inv setArgument:&t atIndex:6];
    [inv setArgument:&state atIndex:7];
    [inv invoke];
}

static void DSHLiveEnd(NSString *verb, NSString *detail,
                       NSInteger step, NSInteger total, NSString *state) {
    Class cls = NSClassFromString(@"DSHLiveBridge");
    if (cls == nil) return;
    id shared = [cls performSelector:NSSelectorFromString(@"shared")];
    if (shared == nil) return;
    SEL sel = NSSelectorFromString(@"endWithVerb:detail:step:total:state:");
    NSMethodSignature *sig = [shared methodSignatureForSelector:sel];
    if (sig == nil) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = shared; inv.selector = sel;
    NSInteger s = step, t = total;
    [inv setArgument:&verb atIndex:2];
    [inv setArgument:&detail atIndex:3];
    [inv setArgument:&s atIndex:4];
    [inv setArgument:&t atIndex:5];
    [inv setArgument:&state atIndex:6];
    [inv invoke];
}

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
@property (nonatomic, strong) AVAudioPlayer *silencePlayer;
@property (nonatomic, assign) BOOL audioKeepAlive;
@end

@implementation DSHSceneDelegate

// 后台保活：Live Activity 的进度更新只能由 App 进程发起；手机操控时 App 会被
// 切到后台，定时器一停灵动岛就不再更新。用「静音音频 + UIBackgroundModes:audio」
// 让进程在后台继续轮询 /progress（只在有进度时播放，空闲即停，省电）。
- (void)setAudioKeepAlive:(BOOL)on {
    if (on == _audioKeepAlive) return;
    _audioKeepAlive = on;
    if (on) {
        AVAudioSession *s = [AVAudioSession sharedInstance];
        [s setCategory:AVAudioSessionCategoryPlayback
           withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
        [s setActive:YES error:nil];
        if (self.silencePlayer == nil) {
            // 1 秒 8kHz 8-bit 单声道静音 WAV（44 字节头 + 8000 字节 0x80）
            unsigned int dataLen = 8000;
            unsigned char hdr[44] = {0};
            memcpy(hdr, "RIFF", 4);
            unsigned int riffLen = 36 + dataLen; memcpy(hdr + 4, &riffLen, 4);
            memcpy(hdr + 8, "WAVEfmt ", 8);
            unsigned int fmtLen = 16; memcpy(hdr + 16, &fmtLen, 4);
            unsigned short pcm = 1, ch = 1, align = 1, bps = 8;
            unsigned int rate = 8000, byteRate = 8000;
            memcpy(hdr + 20, &pcm, 2); memcpy(hdr + 22, &ch, 2);
            memcpy(hdr + 24, &rate, 4); memcpy(hdr + 28, &byteRate, 4);
            memcpy(hdr + 32, &align, 2); memcpy(hdr + 34, &bps, 2);
            memcpy(hdr + 36, "data", 4); memcpy(hdr + 40, &dataLen, 4);
            NSMutableData *wav = [NSMutableData dataWithBytes:hdr length:44];
            unsigned char sil[8000]; memset(sil, 0x80, sizeof(sil));
            [wav appendBytes:sil length:sizeof(sil)];
            self.silencePlayer = [[AVAudioPlayer alloc] initWithData:wav error:nil];
            self.silencePlayer.numberOfLoops = -1;
            self.silencePlayer.volume = 0.0;
        }
        [self.silencePlayer play];
    } else {
        [self.silencePlayer stop];
        [[AVAudioSession sharedInstance] setActive:NO
            withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    }
}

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
            [self setAudioKeepAlive:running];
            if (running) {
                DSHLiveStart(@"DSH 手机操控", verb, detail, step, total, state);
            } else {
                DSHLiveEnd(verb, detail, step, total, state);
            }
        });
    }] resume];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    [self.progressTimer invalidate];
    self.progressTimer = nil;
}

@end
