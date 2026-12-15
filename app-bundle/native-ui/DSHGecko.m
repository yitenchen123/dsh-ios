//
//  DSHGecko.m
//  移植自 twoyears666/dsh-ios 的 DSHGecko.m（+ 键盘避让容器）。
//
#import "DSHGecko.h"
#import <string.h>
#import <dlfcn.h>
#import <spawn.h>
#import <sys/wait.h>
#import <signal.h>

extern char **environ;

static void *gFrameworkHandle = NULL;
static BOOL gBootstrapped = NO;

typedef void (*DSHBootstrapFn)(int32_t argc, char * _Nullable * _Nullable argv);
typedef const char *(*DSHVersionFn)(void);

@interface DSHGeckoKeyboardContainerVC : UIViewController
@property (nonatomic, strong) UIViewController *content;
@property (nonatomic, assign) BOOL showsCloseButton;
@end

@implementation DSHGecko

+ (NSString *)frameworkPath {
    return [[[NSBundle mainBundle] bundlePath]
            stringByAppendingPathComponent:@"Frameworks/GeckoShell.framework/GeckoShell"];
}

+ (BOOL)loadFramework {
    if (gFrameworkHandle != NULL) return YES;

    NSString *path = [self frameworkPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        NSLog(@"[gecko] 没有 GeckoShell.framework（%@）", path);
        return NO;
    }

    gFrameworkHandle = dlopen(path.fileSystemRepresentation, RTLD_NOW);
    if (gFrameworkHandle == NULL) {
        const char *err = dlerror();
        NSLog(@"[gecko] dlopen 失败: %s", err ? err : "unknown");
        return NO;
    }
    NSLog(@"[gecko] GeckoShell.framework 已加载");
    return YES;
}

+ (BOOL)available {
    if (![self loadFramework]) return NO;
    if (NSClassFromString(@"GSHShell") == nil) {
        NSLog(@"[gecko] 找不到 GSHShell 类（GeckoView 可能没嵌进去）");
        return NO;
    }
    return YES;
}

+ (BOOL)bootstrapWithArgc:(int)argc argv:(char **)argv {
    if (gBootstrapped) return YES;
    if (![self loadFramework]) return NO;

    DSHBootstrapFn fn = (DSHBootstrapFn)dlsym(gFrameworkHandle, "gsh_bootstrap");
    if (fn == NULL) {
        NSLog(@"[gecko] dlsym gsh_bootstrap 失败");
        return NO;
    }

    NSLog(@"[gecko] 初始化 Gecko 运行时…");
    // gecko-shell 的 embed-kit 在 gsh_bootstrap 之后**自动接管** JIT attach，
    // 不要在这里再 attach 一次（两边同时 attach 会互相干扰）。
    fn((int32_t)argc, argv);
    gBootstrapped = YES;
    NSLog(@"[gecko] Gecko 运行时初始化完成，版本 %@", [self geckoVersion] ?: @"?");
    return YES;
}

+ (NSString *)geckoVersion {
    if (gFrameworkHandle == NULL) return nil;
    DSHVersionFn fn = (DSHVersionFn)dlsym(gFrameworkHandle, "gsh_gecko_version");
    if (fn == NULL) return nil;
    const char *v = fn();
    return v ? [NSString stringWithUTF8String:v] : nil;
}

+ (UIViewController *)makeViewControllerWithURL:(NSString *)url {
    if (![self available]) return nil;

    Class cls = NSClassFromString(@"GSHShell");
    SEL sel = NSSelectorFromString(@"makeViewControllerWithURL:");
    if (cls == nil || ![cls respondsToSelector:sel]) {
        NSLog(@"[gecko] ✗ GSHShell 不支持 makeViewControllerWithURL:");
        return nil;
    }

    NSLog(@"[gecko] 创建 Gecko 视图控制器: %@", url);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id vc = [cls performSelector:sel withObject:url];
#pragma clang diagnostic pop
    return [vc isKindOfClass:[UIViewController class]] ? (UIViewController *)vc : nil;
}

+ (UIViewController *)makeKeyboardWrappedViewControllerWithURL:(NSString *)url {
    UIViewController *vc = [self makeViewControllerWithURL:url];
    if (vc == nil) return nil;
    DSHGeckoKeyboardContainerVC *box = [[DSHGeckoKeyboardContainerVC alloc] init];
    box.content = vc;
    box.showsCloseButton = YES;
    return box;
}

+ (UIViewController *)makeMainViewControllerWithURL:(NSString *)url {
    UIViewController *vc = [self makeViewControllerWithURL:url];
    if (vc == nil) return nil;
    DSHGeckoKeyboardContainerVC *box = [[DSHGeckoKeyboardContainerVC alloc] init];
    box.content = vc;
    box.showsCloseButton = NO;   // 主界面没有原生下层，不显示 ✕
    return box;
}

@end

#pragma mark - 键盘避让容器

@implementation DSHGeckoKeyboardContainerVC {
    CGFloat _keyboardInset;
    NSString *_lastBgHex;
    NSTimer *_bgTimer;
}

- (instancetype)init {
    if ((self = [super init])) {
        _showsCloseButton = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:1.0];

    if (self.content != nil) {
        [self addChildViewController:self.content];
        UIView *cv = self.content.view;
        cv.translatesAutoresizingMaskIntoConstraints = YES;
        cv.autoresizingMask = UIViewAutoresizingNone;
        cv.frame = self.view.bounds;
        [self.view addSubview:cv];
        [self.content didMoveToParentViewController:self];
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(keyboardWillChangeFrame:)
               name:UIKeyboardWillChangeFrameNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardWillHide:)
               name:UIKeyboardWillHideNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardDidHide:)
               name:UIKeyboardDidHideNotification object:nil];

    _bgTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
                                              selector:@selector(syncPageBackground)
                                              userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_bgTimer forMode:NSRunLoopCommonModes];

    // 关闭按钮：仅设置页等二级入口需要（主界面形态 showsCloseButton=NO）。
    if (!self.showsCloseButton) return;
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"✕" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    close.layer.cornerRadius = 16;
    close.frame = CGRectMake([UIScreen mainScreen].bounds.size.width - 44, 44, 32, 32);
    close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [close addTarget:self action:@selector(dismissGecko) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];
}

- (void)dismissGecko {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_bgTimer invalidate];
    _bgTimer = nil;
}

- (void)syncPageBackground {
    NSString *hex = [[NSUserDefaults standardUserDefaults] stringForKey:@"dsh.page.background"];
    if (hex.length != 6) return;
    if ([hex isEqualToString:_lastBgHex]) return;
    unsigned int v = 0;
    if (![[NSScanner scannerWithString:hex] scanHexInt:&v]) return;
    _lastBgHex = [hex copy];
    UIColor *c = [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                                 green:((v >> 8) & 0xFF) / 255.0
                                  blue:(v & 0xFF) / 255.0 alpha:1.0];
    [UIView animateWithDuration:0.2 animations:^{
        self.view.backgroundColor = c;
    }];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self applyContentFrame];
}

- (void)applyContentFrame {
    if (self.content == nil) return;
    CGRect b = self.view.bounds;
    CGFloat h = b.size.height - _keyboardInset;
    if (h < 0) h = 0;
    self.content.view.frame = CGRectMake(0, 0, b.size.width, h);
}

- (void)keyboardWillChangeFrame:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    CGRect endInScreen = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect endLocal = [self.view convertRect:endInScreen fromView:nil];
    CGFloat viewBottom = CGRectGetMaxY(self.view.bounds);
    CGFloat overlap = viewBottom - CGRectGetMinY(endLocal);
    if (CGRectGetMinY(endLocal) >= viewBottom) overlap = 0;
    if (overlap < 0) overlap = 0;
    if (overlap > self.view.bounds.size.height) overlap = self.view.bounds.size.height;
    _keyboardInset = overlap;
    [self animateLayoutWithInfo:info];
}

- (void)keyboardWillHide:(NSNotification *)note {
    _keyboardInset = 0;
    [self animateLayoutWithInfo:note.userInfo];
}

- (void)keyboardDidHide:(NSNotification *)note {
    if (_keyboardInset == 0) return;
    _keyboardInset = 0;
    [self applyContentFrame];
}

- (void)animateLayoutWithInfo:(NSDictionary *)info {
    NSTimeInterval dur = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (dur <= 0) dur = 0.25;
    NSInteger curve = [info[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:dur delay:0
                        options:(UIViewAnimationOptions)(curve << 16)
                     animations:^{ [self applyContentFrame]; } completion:nil];
}

@end
