#import <UIKit/UIKit.h>
#import "DSHAppDelegate.h"
#import "DSHGecko.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        // 必须在 Gecko / XUL 加载前装好：避免键盘候选栏触发 CoreImage GLContext 崩溃
        DSHInstallCoreImageMetalFallback();
        // 内嵌 Gecko（embed-kit）可用时：gsh_bootstrap → GeckoRuntime.main
        // → XRE_main（Firefox 主循环，**不会返回**）→ 内部调
        // UIApplicationMain(..., @"AppShellDelegate") → 系统按 Info.plist
        // 的 scene manifest 实例化 DSHSceneDelegate → 界面出来。
        // 因此这条路径下不要再自己调 UIApplicationMain。
        //
        // Gecko 不可用时：bootstrap 返回 NO，我们自己调 UIApplicationMain
        // 走同样的 scene 路径，界面照常出来（网页走 Safari 兜底）。
        if ([DSHGecko bootstrapWithArgc:argc argv:argv]) {
            NSLog(@"[dsh] ⚠ Gecko bootstrap 返回了，转入普通 App 启动");
        }
        return UIApplicationMain(argc, argv, nil,
                                 NSStringFromClass([DSHAppDelegate class]));
    }
}
