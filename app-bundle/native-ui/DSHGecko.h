//
//  DSHGecko.h
//  把 GeckoShell.framework（Gecko 渲染层）接进 DSH。
//
//  移植自 twoyears666/dsh-ios（验证可在越狱 iOS 手签 App 内跑通官方 Web UI）。
//  设计要点：**链接期零依赖**。
//    · framework 用 dlopen 在运行时加载
//    · Swift 侧的类/函数用 dlsym / NSClassFromString 取
//  这样即使 Gecko 没装好、或者扩展起不来，dsh 主程序也能正常启动，
//  只是降级到 Safari 兜底 —— 不会因为一个可选渲染器而整个 App 起不来。
//
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DSHGecko : NSObject

/// 加载 GeckoShell.framework 并初始化 Gecko 主进程运行时。
/// 必须在 UIApplicationMain 之前调用（Gecko 要拿 argc/argv，且会接管主循环）。
/// 返回 YES 表示 framework 加载 + 初始化都成功。
+ (BOOL)bootstrapWithArgc:(int)argc argv:(char * _Nullable * _Nullable)argv;

/// Gecko 是否可用（framework 已加载且 GeckoView 在）
+ (BOOL)available;

/// Gecko 引擎版本（不可用时返回 nil）
+ (nullable NSString *)geckoVersion;

/// 创建一个全屏 Gecko 视图控制器加载 url（不可用时返回 nil）。
+ (nullable UIViewController *)makeViewControllerWithURL:(NSString *)url;

/// 同上，但外层包一层键盘避让容器（Gecko 自己不做键盘避让）。
+ (nullable UIViewController *)makeKeyboardWrappedViewControllerWithURL:(NSString *)url;

/// 主界面形态（与 DSH 官方 App 一致）：全屏 Gecko 工作台，不带关闭按钮。
+ (nullable UIViewController *)makeMainViewControllerWithURL:(NSString *)url;

@end

NS_ASSUME_NONNULL_END
