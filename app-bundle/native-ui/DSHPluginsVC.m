/*
 * DSHPluginsVC — 插件面板（P2 基础版：展示静态说明 + 网页入口）。
 */
#import "DSHPluginsVC.h"

@implementation DSHPluginsVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"插件";
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(24, 60, self.view.bounds.size.width - 48, 120)];
    l.text = @"插件管理请在网页工作台中操作。\n\n设置 → 打开 DSH 网页工作台 → 插件。";
    l.textColor = [UIColor colorWithWhite:0.7 alpha:1.0];
    l.font = [UIFont systemFontOfSize:16];
    l.numberOfLines = 0;
    [self.view addSubview:l];
}
@end
