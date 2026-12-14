/*
 * DSHWebVC — 主界面：全屏 WKWebView 加载 DSH 官方 Web UI（与桌面端同构）。
 *
 * 来源优先级（与 daemon 动态端口状态文件一致）：
 *   /var/jb/var/log/dsh-app/web-port  -> 端口（daemon 启动时选定并原子写）
 *   /var/jb/var/log/dsh-app/web-token -> loopback token（与引擎固定 token 同源）
 * 读不到则回退到编译期常量 3080 / kDefaultToken，绝不白屏。
 *
 * 关键设计（+ios24.12.1 闪退修复）：
 *  1) 观感 = 官方桌面端：全屏 WebView，隐藏一切浏览器 chrome，就是普通 APP。
 *  2) rootless 手签 App 的 WKWebView 可能无法启动 WebContent XPC（见历史实测）。
 *     因此内置「看门狗」：WebView 若在 6s 内没有 didFinish / 进程崩溃 / 加载失败，
 *     自动降级到 SFSafariViewController 打开同一 URL，保证「不断」。
 *  3) 灵动岛进度由独立 SpringBoard HUD 读 hud.json 驱动，与本界面完全解耦，
 *     不依赖 WebView，也不依赖 APNs。DSH 内部不再显示任何进度 HUD / 胶囊。
 *  4) 【闪退根因修复】24.12 把 targetURL 的赋值挪到 ensureDaemonThenLoad 的
 *     waitpid 之后；而 WebContent 若在赋值前崩溃，degradeToSafari 会拿到 nil
 *     URL 并抛 NSInvalidArgumentException（SIGABRT）。本版三处加固：
 *       a. viewDidLoad 里同步先赋 targetURL（buildURL 恒返回非 nil）；
 *       b. degradeToSafari 对 URL 做 fallback + nil 早退，绝不 initWithURL:nil；
 *       c. ensureDaemonThenLoad 去掉阻塞式 waitpid，改后台异步探活。
 */
#import "DSHWebVC.h"
#import "DSHSettingsVC.h"
#import "DSHGecko.h"
#import <WebKit/WebKit.h>
#import <SafariServices/SafariServices.h>
#import <spawn.h>
#import <unistd.h>
#import <dispatch/dispatch.h>

extern char **environ;

static NSString *const kPortFile  = @"/var/jb/var/log/dsh-app/web-port";
static NSString *const kTokenFile = @"/var/jb/var/log/dsh-app/web-token";
static NSString *const kDefaultPort  = @"3080";
static NSString *const kDefaultToken = @"dshios-fixed-token-8f3a2c";

@interface DSHWebVC () <WKNavigationDelegate, WKUIDelegate, SFSafariViewControllerDelegate>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSTimer *watchdog;
@property (nonatomic, assign) BOOL didFinish;
@property (nonatomic, assign) BOOL degraded;
@property (nonatomic, assign) BOOL attemptingDegrade;
@property (nonatomic, strong) NSURL *targetURL;
@end

@implementation DSHWebVC

- (NSString *)readFile:(NSString *)path fallback:(NSString *)fb {
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return (s.length > 0) ? s : fb;
}
- (NSString *)port  { return [self readFile:kPortFile  fallback:kDefaultPort]; }
- (NSString *)token { return [self readFile:kTokenFile fallback:kDefaultToken]; }

- (NSURL *)buildURL {
    NSString *u = [NSString stringWithFormat:@"http://127.0.0.1:%@/?token=%@", [self port], [self token]];
    return [NSURL URLWithString:u];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.12 alpha:1.0];
    self.title = @"DeepSeek Harness";
    // 【闪退修复 a】必须先同步赋好 targetURL。buildURL 读状态文件且带
    // 3080/固定 token 的 fallback，恒返回非 nil。这样即便下面的 ensure
    // 还没返回、WebContent 就崩溃触发 degradeToSafari，也不会 initWithURL:nil。
    self.targetURL = [self buildURL];
    // 内嵌 Gecko 优先：Gecko 可用时它才是能真正渲染官方 Web UI 的路径；
    // 不可用才走 WKWebView → SFSafari 的旧兜底链。
    if ([DSHGecko available]) {
        UIViewController *g = [DSHGecko makeKeyboardWrappedViewControllerWithURL:self.targetURL.absoluteString];
        if (g != nil) {
            g.modalPresentationStyle = UIModalPresentationFullScreen;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [weakSelf presentViewController:g animated:NO completion:nil];
            });
            [self ensureDaemonInBackground];
            return;
        }
    }
    [self buildWebView];
    [self buildSettingsButton];
    [self loadTarget];
    // +ios24.12：像官方桌面端那样，App 打开就主动拉起 DSH 引擎。
    // 但【闪退修复 c】改为「后台异步 ensure」：不再阻塞 waitpid、不再延迟
    // targetURL 赋值。页面先用 fallback URL 正常加载；ensure 完成后若读到
    // 真实端口与当前不同，才回主线程更新 targetURL 并 reload 一次。
    [self ensureDaemonInBackground];
}

// 后台主动拉起 daemon（保留 +ios24.12 的「点开即启动」体验），但不阻塞、
// 不延迟页面加载。helper 缺失/失败都静默，页面已经用 fallback URL 正常加载。
- (void)ensureDaemonInBackground {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        const char *helper = "/var/jb/usr/bin/dsh-app-helper";
        if (access(helper, X_OK) != 0) return;
        pid_t pid = -1;
        char *const argv[] = { (char *)helper, NULL };
        // helper 自身执行 setuid(0) + dsh-app-ctl ensure（幂等，已跑即返回）。
        // 关键：这里是 fire-and-forget —— 用 posix_spawn 后不 waitpid，
        // 避免后台线程卡在 __wait4，也避免把 targetURL 赋值押在它之后。
        if (posix_spawn(&pid, helper, NULL, NULL, argv, environ) != 0 || pid <= 0) return;
        // 给 ensure 一点时间写 web-port 状态文件，再回主线程比对端口。
        // 用 dispatch_after 而非 waitpid：不占线程、不阻塞任何队列。
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.degraded) return;
            NSString *freshPort = [self readFile:kPortFile fallback:kDefaultPort];
            NSString *curPort = self.targetURL.port ? [self.targetURL.port stringValue] : kDefaultPort;
            if (![freshPort isEqualToString:curPort]) {
                // daemon 选了不同端口：用真实端口重建 URL 并刷新页面。
                self.targetURL = [self buildURL];
                [self loadTarget];
            }
        });
    });
}

#pragma mark - WebView
- (void)buildWebView {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.allowsInlineMediaPlayback = YES;
    WKPreferences *pref = [[WKPreferences alloc] init];
    pref.javaScriptEnabled = YES;
    cfg.preferences = pref;
    if (@available(iOS 10.0, *)) {
        cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    }
    WKWebView *w = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    w.translatesAutoresizingMaskIntoConstraints = NO;
    w.navigationDelegate = self;
    w.UIDelegate = self;
    w.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.12 alpha:1.0];
    w.opaque = NO;
    [self.view addSubview:w];
    [NSLayoutConstraint activateConstraints:@[
        [w.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [w.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [w.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [w.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    if (@available(iOS 11.0, *)) {
        w.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    self.web = w;
}

- (void)loadTarget {
    NSURLRequest *req = [NSURLRequest requestWithURL:self.targetURL
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
    [self.web loadRequest:req];
    // 看门狗：6s 内没 didFinish 或 WebContent 崩溃 -> 降级 SFSafari。
    self.didFinish = NO;
    __weak typeof(self) weakSelf = self;
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:6.0 repeats:NO block:^(NSTimer *t) {
        if (!weakSelf.didFinish && !weakSelf.degraded) [weakSelf degradeToSafari];
    }];
}

#pragma mark - 降级通道（保证「不断」）
- (void)degradeToSafari {
    if (self.degraded || self.attemptingDegrade) return;
    // 【闪退修复 b】绝不把 nil 传给 initWithURL:。24.12 的 SIGABRT 就是这里。
    // targetURL 已在 viewDidLoad 同步赋好；这里再筑一道 fallback 防线。
    NSURL *u = self.targetURL ?: [self buildURL];
    if (!u) return;  // 极端兜底：URL 为空就什么都不做，绝不 initWithURL:nil。
    self.attemptingDegrade = YES;
    [self.watchdog invalidate];
    self.watchdog = nil;
    // WebContent 崩溃回调可能从非主线程派发、也可能早到 view 还没上 window。
    // 因此回主线程后轮询等待 window 就绪（最多 ~1s），成功后才 present，
    // 避免 "view not in window hierarchy" 异常，也避免过早标记 degraded 导致黑屏。
    [self presentSafariWithURL:u attempts:10];
}

- (void)presentSafariWithURL:(NSURL *)u attempts:(int)left {
    if ([NSThread isMainThread]) {
        if (self.degraded) return;
        if (!self.view.window) {
            if (left > 0) {
                __weak typeof(self) weakSelf = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [weakSelf presentSafariWithURL:u attempts:left - 1];
                });
            } else {
                self.attemptingDegrade = NO;  // 给后续回调一次重试机会
            }
            return;
        }
        if (self.presentedViewController) {
            self.attemptingDegrade = NO;
            return;
        }
        self.degraded = YES;
        self.attemptingDegrade = NO;
        SFSafariViewController *sf = [[SFSafariViewController alloc] initWithURL:u];
        sf.delegate = self;
        if (@available(iOS 10.0, *)) {
            sf.preferredBarTintColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.12 alpha:1.0];
            sf.preferredControlTintColor = [UIColor colorWithRed:0.20 green:0.78 blue:0.62 alpha:1.0];
        }
        [self presentViewController:sf animated:NO completion:nil];
    } else {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf presentSafariWithURL:u attempts:left];
        });
    }
}
- (void)safariViewControllerDidFinish:(SFSafariViewController *)c {
    [c dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - WKNavigationDelegate
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.didFinish = YES;
    [self.watchdog invalidate];
    self.watchdog = nil;
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (!self.didFinish) [self degradeToSafari];
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (!self.didFinish) [self degradeToSafari];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (!self.didFinish) [self degradeToSafari];
}

// 外部链接交系统浏览器，绝不跳出 loopback。
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *u = action.request.URL;
    NSString *host = u.host ?: @"";
    if ([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }
    NSString *scheme = u.scheme ?: @"";
    if ([scheme isEqualToString:@"about"] || [scheme isEqualToString:@"data"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }
    if (action.navigationType == WKNavigationTypeLinkActivated && u) {
        if ([[UIApplication sharedApplication] canOpenURL:u]) {
            [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
        }
    }
    decisionHandler(WKNavigationActionPolicyCancel);
}

// JS 弹窗转原生，避免静默丢弃。
- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"DeepSeek Harness"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *a) { completionHandler(); }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"DeepSeek Harness"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *a) { completionHandler(NO); }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *a) { completionHandler(YES); }]];
    [self presentViewController:ac animated:YES completion:nil];
}

// +ios24.12.1：DSH 内部不再显示任何进度 HUD / 胶囊。
// 进度唯一出口 = 灵动岛 SpringBoard 药丸（读 hud.json，see HUDOverlay.m）。
// 原来的 buildCapsule / pollBridge 已移除，避免进度重复、也去掉一条轮询线程。

#pragma mark - 设置入口（设置页里仍保留网页兜底与桥状态）
- (void)buildSettingsButton {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *gear = [UIImage systemImageNamed:@"gearshape.fill"];
    if (gear) [b setImage:gear forState:UIControlStateNormal];
    else [b setTitle:@"设置" forState:UIControlStateNormal];
    b.tintColor = [UIColor whiteColor];
    b.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    b.layer.cornerRadius = 17;
    b.frame = CGRectMake(self.view.bounds.size.width - 50, 8, 34, 34);
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [b addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:b];
}
- (void)openSettings {
    DSHSettingsVC *s = [[DSHSettingsVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:s];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)dealloc {
    [self.watchdog invalidate];
}

@end
