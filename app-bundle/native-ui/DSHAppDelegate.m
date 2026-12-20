/*
 * DSHAppDelegate — 原生 DSH App 入口（Scene 生命周期）。
 *
 * 形态对齐 DSH 官方 App / twoyears666/dsh-ios：
 *   1) 冷启动先显示启动遮罩（spinner + 状态），后台确保内核已启动；
 *   2) 裸 socket 探活 http://127.0.0.1:<port>/?token=... 返回 200/303 后，
 *      直接全屏呈现内嵌 Gecko 的官方 Web 工作台（无原生界面、无按钮 chrome）；
 *   3) 退后台内核继续跑（launchd 守护 + App 侧音频保活刷新灵动岛）；
 *   4) 回到前台重新探活：活着就重建 Gecko 视图拿最新状态，死了自动重启内核；
 *   5) 启动失败自动重试（周期性重新 ensure daemon），轻点屏幕可手动重试。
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
#import "DSHTransport.h"
#import "DSHGecko.h"
#import "DSHWebVC.h"
#import "DSHAppGroupStore.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

// Gecko 加载后，系统键盘候选栏首次创建 CoreImage 的 GL 上下文会在
// CI::GLContext 里空指针崩溃（iOS 16 + 越狱环境）。把 CIContext 的
// 默认创建路径切到 Metal，绕过出问题的 EAGL/GLContext 初始化。
static IMP gDSHOriginalCIContextWithOptions = NULL;

static CIContext *DSHMakeMetalCIContext(id self, SEL _cmd, NSDictionary *options) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (device != nil) {
        NSDictionary *opts = [options isKindOfClass:[NSDictionary class]] ? options : @{};
        CIContext *ctx = [CIContext contextWithMTLDevice:device options:opts];
        if (ctx != nil) {
            return ctx;
        }
    }
    if (gDSHOriginalCIContextWithOptions != NULL) {
        return ((CIContext *(*)(id, SEL, NSDictionary *))gDSHOriginalCIContextWithOptions)(self, _cmd, options);
    }
    return nil;
}

void DSHInstallCoreImageMetalFallback(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSClassFromString(@"CIContext");
        if (cls == Nil) {
            return;
        }
        Method m = class_getClassMethod(cls, @selector(contextWithOptions:));
        if (m == NULL) {
            return;
        }
        gDSHOriginalCIContextWithOptions = method_setImplementation(m, (IMP)DSHMakeMetalCIContext);
    });
}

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

#pragma mark - 启动遮罩（对齐官方 App：只有 spinner + 状态，没有原生界面）

@interface DSHBootVC : UIViewController
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, copy) void (^onTap)(void);
- (void)setStatus:(NSString *)status;
@end

@implementation DSHBootVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:1.0];

    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.spinner.color = [UIColor whiteColor];
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.spinner];

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.text = @"DeepSeek Harness";
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.titleLabel];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"正在启动内核…";
    self.statusLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.statusLabel];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.spinner.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [self.spinner.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor constant:-48],
        [self.titleLabel.topAnchor constraintEqualToAnchor:self.spinner.bottomAnchor constant:18],
        [self.titleLabel.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [self.statusLabel.topAnchor constraintEqualToAnchor:self.titleLabel.bottomAnchor constant:10],
        [self.statusLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:28],
        [self.statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-28],
        [self.statusLabel.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    ]];
    [self.spinner startAnimating];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap)];
    [self.view addGestureRecognizer:tap];
}

- (void)setStatus:(NSString *)status {
    if (![NSThread isMainThread]) {
        NSString *s = [status copy];
        dispatch_async(dispatch_get_main_queue(), ^{ [self setStatus:s]; });
        return;
    }
    self.statusLabel.text = status;
}

- (void)handleTap {
    if (self.onTap) self.onTap();
}

@end

#pragma mark - SceneDelegate

@interface DSHSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) DSHBootVC *bootVC;
@property (nonatomic, strong) UIViewController *geckoVC;
@property (nonatomic, strong) NSTimer *progressTimer;
@property (nonatomic, strong) NSTimer *probeTimer;
@property (nonatomic, assign) BOOL probing;
@property (nonatomic, assign) BOOL ready;          // 内核已就绪、Gecko 已呈现
@property (nonatomic, assign) BOOL rebuilding;     // 前台重建中，忽略重复请求
@property (nonatomic, assign) NSInteger tries;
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

    self.bootVC = [[DSHBootVC alloc] init];
    __weak typeof(self) weakSelf = self;
    self.bootVC.onTap = ^{ [weakSelf manualRetry]; };
    window.rootViewController = self.bootVC;
    [window makeKeyAndVisible];
    self.window = window;

    [self startProgressPolling];
    [self beginBootFlow];
    NSLog(@"[dsh] SceneDelegate 已连接：启动页已显示，开始拉起内核");
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    // 从后台回来：进度轮询若被系统暂停，重新挂上。
    if (self.progressTimer == nil) [self startProgressPolling];

    if (self.ready) {
        [self foregroundCheck];
    } else if (self.probeTimer == nil) {
        [self beginBootFlow];
    }
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    // 内核由 launchd / detached 进程持有，退后台继续跑（官方 App 行为）。
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    [self.progressTimer invalidate];
    self.progressTimer = nil;
    [self.probeTimer invalidate];
    self.probeTimer = nil;
}

#pragma mark - 自启动内核 + 探活

- (void)beginBootFlow {
    self.ready = NO;
    self.tries = 0;
    self.probing = NO;
    [self startProbeTimer];
    [self.bootVC setStatus:@"正在启动内核…"];
    [[DSHTransport shared] ensureDaemonInBackground];
    [self probeNow];
}

- (void)manualRetry {
    if (self.ready || self.probing) return;
    self.tries = 0;
    [self.bootVC setStatus:@"正在重新拉起内核…"];
    [[DSHTransport shared] ensureDaemonInBackground];
    [self probeNow];
}

- (void)startProbeTimer {
    if (self.probeTimer != nil) return;
    self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self
        selector:@selector(probeNow) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.probeTimer forMode:NSRunLoopCommonModes];
}

- (void)stopProbeTimer {
    [self.probeTimer invalidate];
    self.probeTimer = nil;
}

- (void)probeNow {
    if (self.probing || self.ready) return;
    self.probing = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger code = [[DSHTransport shared] probeStatus];
        dispatch_async(dispatch_get_main_queue(), ^{
            DSHSceneDelegate *self = weakSelf;
            if (!self) return;
            self.probing = NO;
            [self handleProbeCode:code];
        });
    });
}

- (void)handleProbeCode:(NSInteger)code {
    if (self.ready) return;
    if (code >= 200 && code < 400) {
        self.ready = YES;
        [self stopProbeTimer];
        [self presentMainGecko];
        return;
    }

    self.tries += 1;
    // 幂等 ensure：首次、以及失败后每 10 次（15 秒）重新拉一次 launchd 服务。
    if (self.tries == 1 || (self.tries % 10) == 0) {
        [[DSHTransport shared] ensureDaemonInBackground];
    }
    if (self.tries <= 4) {
        [self.bootVC setStatus:@"正在启动内核…"];
    } else if (self.tries <= 20) {
        [self.bootVC setStatus:[NSString stringWithFormat:
            @"内核启动中…（已等待 %ld 秒）\n首次启动需加载插件，请稍候",
            (long)(self.tries * 1.5)]];
    } else {
        [self.bootVC setStatus:[NSString stringWithFormat:
            @"内核启动较慢或异常（HTTP %ld）…\n仍在自动重试，也可轻点屏幕立即重试",
            (long)code]];
    }
}

/// 回到前台：内核活着就重建 Gecko 视图拿最新页面状态；死了自动重启内核。
- (void)foregroundCheck {
    if (!self.ready || self.rebuilding || self.probing) return;
    self.probing = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger code = [[DSHTransport shared] probeStatus];
        dispatch_async(dispatch_get_main_queue(), ^{
            DSHSceneDelegate *self = weakSelf;
            if (!self) return;
            self.probing = NO;
            if (code >= 200 && code < 400) {
                NSLog(@"[dsh] 回到前台：内核正常（HTTP %ld），重建 Gecko 视图", (long)code);
                [self presentMainGecko];
            } else {
                NSLog(@"[dsh] 回到前台：内核已不在（HTTP %ld），自动重启", (long)code);
                self.ready = NO;
                self.rebuilding = NO;
                [self presentBootScreen];
                [self beginBootFlow];
            }
        });
    });
}

#pragma mark - 呈现：启动遮罩 / 全屏 Gecko 官方 Web UI

- (void)presentBootScreen {
    if (self.bootVC.presentedViewController != nil) {
        [self.bootVC dismissViewControllerAnimated:NO completion:nil];
    }
    self.geckoVC = nil;
}

/// 全屏呈现内嵌 Gecko 的官方 Web 工作台（主界面，无关闭按钮）。
/// 若已有旧视图（前台重建 / 首次启动）先 dismiss 再 present，避免
/// "Attempt to present ... which is already presenting"。
- (void)presentMainGecko {
    if (self.rebuilding) return;
    self.rebuilding = YES;

    NSURL *url = [[DSHTransport shared] rootURLWithToken];
    UIViewController *vc = nil;
    if ([DSHGecko available]) {
        vc = [DSHGecko makeMainViewControllerWithURL:url.absoluteString];
    }
    if (vc == nil) {
        // 极端兜底：Gecko 不可用时用旧的全屏 Web/safari 容器（正常设备不会走到）
        DSHWebVC *web = [[DSHWebVC alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:web];
        nav.navigationBarHidden = YES;
        vc = nav;
    }
    vc.modalPresentationStyle = UIModalPresentationFullScreen;

    void (^show)(void) = ^{
        [self.bootVC presentViewController:vc animated:NO completion:^{
            self.geckoVC = vc;
            self.rebuilding = NO;
            NSLog(@"[dsh] 全屏工作台已呈现: %@", url.absoluteString);
        }];
    };

    if (self.bootVC.presentedViewController != nil) {
        [self.bootVC dismissViewControllerAnimated:NO completion:show];
    } else {
        show();
    }
}

#pragma mark - 灵动岛进度轮询（原样保留）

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

@end
