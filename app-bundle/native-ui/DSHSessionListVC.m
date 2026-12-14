/*
 * DSHSessionListVC — 复刻 DSH 官方 Web UI 的左栏会话列表（首页）。
 *
 * 视觉对齐 dsh-client-ui-theme 的 dark token：
 *   背景 bluish-950、主色 deepseek-500 rgb(65,118,230)、superellipse 圆角。
 * 顶部：FishLogo + 标题「DeepSeek Harness」；「新会话」行右侧上传图标=导入入口
 * （对齐官方 dsh-deepseek-chat-import 注入 sidebar.session.action 的位置）。
 * 会话行状态：进行中 / 等待审批 / 等待回答（对齐官方 SessionRow）。
 */
#import "DSHSessionListVC.h"
#import "DSHChatVC.h"
#import "DSHImportVC.h"
#import "DSHSettingsVC.h"
#import "DSHSessionStore.h"
#import "DSHModels.h"
#import "DSHRpcClient.h"
#import "DSHTransport.h"

@interface DSHSessionListVC () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSArray<DSHSession *> *sessions;
@property (nonatomic, strong) UIRefreshControl *refresh;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation DSHSessionListVC

- (UIColor *)bg   { return [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0]; }
- (UIColor *)card { return [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0]; }
- (UIColor *)accent { return [UIColor colorWithRed:65/255.0 green:118/255.0 blue:230/255.0 alpha:1.0]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"DeepSeek Harness";
    self.view.backgroundColor = [self bg];
    self.navigationController.navigationBar.barStyle = UIBarStyleBlack;
    self.navigationController.navigationBar.tintColor = [UIColor whiteColor];

    // 右上角设置入口（网页版入口在设置页里，对齐官方底部设置）。
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape.fill"]
                                         style:UIBarButtonItemStylePlain
                                        target:self action:@selector(openSettings)];

    // 顶部状态条（连接状态）。
    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 6, self.view.bounds.size.width - 32, 20)];
    self.statusLabel.text = @"连接中…";
    self.statusLabel.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    self.statusLabel.font = [UIFont systemFontOfSize:12];
    [self.view addSubview:self.statusLabel];

    CGFloat top = 32;
    self.table = [[UITableView alloc] initWithFrame:CGRectMake(0, top, self.view.bounds.size.width, self.view.bounds.size.height - top)
                                             style:UITableViewStylePlain];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.backgroundColor = [self bg];
    self.table.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    self.table.rowHeight = 64;
    [self.table registerClass:[UITableViewCell class] forCellReuseIdentifier:@"session"];
    self.refresh = [[UIRefreshControl alloc] init];
    self.refresh.tintColor = [self accent];
    [self.refresh addTarget:self action:@selector(load) forControlEvents:UIControlEventValueChanged];
    self.table.refreshControl = self.refresh;
    [self.view addSubview:self.table];

    // 顶部操作条：对齐官方左栏「新会话」行 + 右侧「导入 DeepSeek 会话」上传图标。
    UIView *hdr = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    hdr.backgroundColor = [self card];
    hdr.layer.cornerRadius = 12;
    hdr.layer.cornerCurve = kCACornerCurveContinuous;
    hdr.layoutMargins = UIEdgeInsetsMake(0, 12, 0, 12);

    UIButton *newBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    newBtn.frame = CGRectMake(12, 8, 200, 40);
    [newBtn setTitle:@"新会话" forState:UIControlStateNormal];
    newBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [newBtn setImage:[UIImage systemImageNamed:@"square.and.pencil"] forState:UIControlStateNormal];
    newBtn.tintColor = [self accent];
    newBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [newBtn addTarget:self action:@selector(newSession) forControlEvents:UIControlEventTouchUpInside];
    [hdr addSubview:newBtn];

    UIButton *importBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    importBtn.frame = CGRectMake(self.view.bounds.size.width - 60, 8, 40, 40);
    [importBtn setImage:[UIImage systemImageNamed:@"square.and.arrow.down"] forState:UIControlStateNormal];
    importBtn.tintColor = [self accent];
    importBtn.accessibilityLabel = @"导入 DeepSeek 会话";
    [importBtn addTarget:self action:@selector(importSessions) forControlEvents:UIControlEventTouchUpInside];
    [hdr addSubview:importBtn];

    self.table.tableHeaderView = hdr;

    // 启动 daemon + 握手 + 拉会话。
    [[DSHTransport shared] ensureDaemonInBackground];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self load]; });
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self load];
}

- (void)load {
    __weak typeof(self) weakSelf = self;
    [[DSHRpcClient shared] ensureReadyWithCompletion:^(BOOL ok) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSError *err = nil;
            NSArray *s = [[DSHSessionStore shared] fetchSessions:&err];
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                if (!self) return;
                self.sessions = s;
                self.statusLabel.text = ok
                    ? (err ? [NSString stringWithFormat:@"连接正常 · %@", err.localizedDescription] : @"连接正常 · 已同步")
                    : @"连接失败 · 请确认 DSH 已启动";
                self.statusLabel.textColor = ok
                    ? [UIColor colorWithWhite:0.55 alpha:1.0]
                    : [UIColor colorWithRed:1.0 green:0.4 blue:0.4 alpha:1.0];
                [self.table reloadData];
                [self.refresh endRefreshing];
            });
        });
    }];
}

#pragma mark - table
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec {
    return self.sessions.count;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"session" forIndexPath:ip];
    DSHSession *s = self.sessions[ip.row];
    c.textLabel.text = s.title.length ? s.title : @"新会话";
    c.textLabel.textColor = [UIColor whiteColor];
    c.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];

    NSString *state = s.running ? @"进行中" : (s.awaitingApproval ? @"等待审批"
                     : (s.awaitingAnswer ? @"等待回答" : @""));
    UIColor *dot = s.running ? [self accent]
                 : (s.awaitingApproval ? [UIColor colorWithRed:1.0 green:0.75 blue:0.3 alpha:1.0]
                 : (s.awaitingAnswer ? [UIColor colorWithRed:1.0 green:0.55 blue:0.4 alpha:1.0]
                 : [UIColor colorWithWhite:0.35 alpha:1.0]));
    UIView *mark = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 8)];
    mark.layer.cornerRadius = 4;
    mark.backgroundColor = dot;
    c.accessoryView = mark;

    c.detailTextLabel.text = state.length ? state : @"会话";
    c.detailTextLabel.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
    c.backgroundColor = [self card];
    c.contentView.backgroundColor = [self card];
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    DSHSession *s = self.sessions[ip.row];
    DSHChatVC *chat = [[DSHChatVC alloc] initWithSessionId:s.sessionId title:s.title];
    [self.navigationController pushViewController:chat animated:YES];
}

// 让 accessory 圆点更居中一点。
- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if (cell.accessoryView) {
        CGRect f = cell.accessoryView.frame;
        cell.accessoryView.frame = CGRectMake(f.origin.x, f.origin.y, 8, 8);
    }
}

#pragma mark - actions
- (void)newSession {
    // 官方 Web UI 的「新会话」= 进入一个空对话（sessionId 为空，发首条消息时创建）。
    DSHChatVC *chat = [[DSHChatVC alloc] initWithSessionId:nil title:@"新会话"];
    [self.navigationController pushViewController:chat animated:YES];
}

- (void)importSessions {
    DSHImportVC *vc = [[DSHImportVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openSettings {
    DSHSettingsVC *s = [[DSHSettingsVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:s];
    [self presentViewController:nav animated:YES completion:nil];
}

@end
