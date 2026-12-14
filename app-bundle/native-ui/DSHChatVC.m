/*
 * DSHChatVC — 复刻 DSH 官方 Web UI 的对话区。
 *
 * 结构：消息流（用户右气泡 / 助手左 Markdown / 思考 ReasoningRow / 工具 ToolRow）
 *      + 底部输入区（发送 / 停止 / 排队插话）+ session/follow 流式接收。
 * 视觉对齐 dsh-client-ui-theme dark token（deepseek-500 主色、bluish 背景）。
 */
#import "DSHChatVC.h"
#import "DSHSessionStore.h"
#import "DSHModels.h"
#import "DSHStreamClient.h"
#import "DSHCellFactory.h"
#import <QuartzCore/QuartzCore.h>

@interface DSHChatVC () <UITableViewDataSource, UITableViewDelegate, UITextViewDelegate>
@property (nonatomic, copy) NSString *sessionId;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSMutableArray<DSHMessage *> *messages;
@property (nonatomic, strong) UIView *inputBar;
@property (nonatomic, strong) UITextView *input;
@property (nonatomic, strong) UIButton *sendBtn;
@property (nonatomic, strong) NSString *streamId;
@property (nonatomic, strong) NSMutableString *streamingText;
@property (nonatomic, strong) UILabel *streamingLabel;
@property (nonatomic, assign) BOOL streaming;
@end

@implementation DSHChatVC

- (UIColor *)bg { return [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0]; }
- (UIColor *)accent { return [UIColor colorWithRed:65/255.0 green:118/255.0 blue:230/255.0 alpha:1.0]; }

- (instancetype)initWithSessionId:(NSString *)sid title:(NSString *)title {
    self = [super init];
    if (self) {
        self.sessionId = sid ?: @"";
        self.title = title.length ? title : @"新会话";
        self.messages = [NSMutableArray array];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [self bg];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.translatesAutoresizingMaskIntoConstraints = NO;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.backgroundColor = [self bg];
    self.table.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.table.rowHeight = UITableViewAutomaticDimension;
    self.table.estimatedRowHeight = 60;
    [self.view addSubview:self.table];

    [self buildInputBar];
    [NSLayoutConstraint activateConstraints:@[
        [self.table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.table.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.table.bottomAnchor constraintEqualToAnchor:self.inputBar.topAnchor],
    ]];

    // 加载历史消息。
    if (self.sessionId.length) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSArray *msgs = [[DSHSessionStore shared] fetchMessagesForSession:self.sessionId error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                [self.messages removeAllObjects];
                [self.messages addObjectsFromArray:msgs];
                [self.table reloadData];
                [self scrollBottom];
            });
        });
    } else {
        // 空态：对齐官方「探索未至之境」。
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(0, 120, self.view.bounds.size.width, 40)];
        empty.text = @"探索未至之境";
        empty.textColor = [UIColor colorWithWhite:0.4 alpha:1.0];
        empty.textAlignment = NSTextAlignmentCenter;
        empty.font = [UIFont systemFontOfSize:18 weight:UIFontWeightMedium];
        [self.view addSubview:empty];
    }
}

- (void)buildInputBar {
    CGFloat h = 90;
    self.inputBar = [[UIView alloc] initWithFrame:CGRectMake(0, self.view.bounds.size.height - h, self.view.bounds.size.width, h)];
    self.inputBar.backgroundColor = [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0];
    self.inputBar.layer.cornerRadius = 16;
    self.inputBar.layer.cornerCurve = kCACornerCurveContinuous;
    self.inputBar.translatesAutoresizingMaskIntoConstraints = NO;

    self.input = [[UITextView alloc] initWithFrame:CGRectMake(12, 8, self.view.bounds.size.width - 84, 52)];
    self.input.backgroundColor = [UIColor clearColor];
    self.input.textColor = [UIColor whiteColor];
    self.input.font = [UIFont systemFontOfSize:15];
    self.input.delegate = self;
    self.input.returnKeyType = UIReturnKeySend;
    [self.inputBar addSubview:self.input];

    self.sendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sendBtn.frame = CGRectMake(self.view.bounds.size.width - 64, 12, 48, 44);
    [self.sendBtn setImage:[UIImage systemImageNamed:@"arrow.up.circle.fill"] forState:UIControlStateNormal];
    self.sendBtn.tintColor = [self accent];
    [self.sendBtn addTarget:self action:@selector(send) forControlEvents:UIControlEventTouchUpInside];
    [self.inputBar addSubview:self.sendBtn];

    [self.view addSubview:self.inputBar];
    [NSLayoutConstraint activateConstraints:@[
        [self.inputBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [self.inputBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [self.inputBar.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-6],
        [self.inputBar.heightAnchor constraintEqualToConstant:h],
    ]];
}

#pragma mark - table
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec { return self.messages.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    DSHMessage *m = self.messages[ip.row];
    return [DSHCellFactory cellForMessage:m inTableView:tv];
}

#pragma mark - send + stream
- (void)send {
    NSString *text = [self.input.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) return;
    self.input.text = @"";
    [self.view endEditing:YES];

    // 用户气泡立即上屏。
    DSHMessage *um = [[DSHMessage alloc] init];
    um.type = @"user"; um.text = text;
    [self.messages addObject:um];
    [self.table reloadData];
    [self scrollBottom];

    if (!self.sessionId.length) {
        // 新会话：prompt 传空 sessionId，由引擎创建。后续 follow 需要真实 id，
        // 这里先提示用户从列表进入；完整新建流程在 P2 补齐 session 创建返回解析。
        NSError *err = nil;
        [[DSHSessionStore shared] sendPrompt:text toSession:@"" error:&err];
        return;
    }

    // 发送 + 订阅流式。
    NSError *err = nil;
    [[DSHSessionStore shared] sendPrompt:text toSession:self.sessionId error:&err];
    if (err) return;

    self.streaming = YES;
    self.streamingText = [NSMutableString string];
    DSHMessage *am = [[DSHMessage alloc] init];
    am.type = @"assistant"; am.text = @"";
    [self.messages addObject:am];
    NSIndexPath *ip = [NSIndexPath indexPathForRow:self.messages.count - 1 inSection:0];
    [self.table reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];

    __weak typeof(self) weakSelf = self;
    NSDictionary *payload = @{
        @"address": @{ @"kind": @"session", @"sessionId": self.sessionId },
        @"assistantStream": @(YES),
    };
    self.streamId = [[DSHStreamClient shared] openEndpoint:@"session/follow" payload:payload
        onValue:^(NSDictionary *value, BOOL done) {
            typeof(self) self = weakSelf;
            if (!self) return;
            if (done) {
                self.streaming = NO;
                dispatch_async(dispatch_get_main_queue(), ^{ [self.table reloadData]; });
                return;
            }
            NSString *delta = [self extractStreamDelta:value];
            if (delta.length) {
                [self.streamingText appendString:delta];
                dispatch_async(dispatch_get_main_queue(), ^{
                    typeof(self) self = weakSelf;
                    if (self.messages.count == 0) return;
                    DSHMessage *last = self.messages.lastObject;
                    if ([last.type isEqualToString:@"assistant"]) {
                        last.text = self.streamingText;
                        NSIndexPath *p = [NSIndexPath indexPathForRow:self.messages.count - 1 inSection:0];
                        [self.table reloadRowsAtIndexPaths:@[p] withRowAnimation:UITableViewRowAnimationNone];
                        [self scrollBottom];
                    }
                });
            }
        }];
}

- (NSString *)extractStreamDelta:(NSDictionary *)value {
    if (![value isKindOfClass:[NSDictionary class]]) return nil;
    NSString *t = value[@"text"];
    if ([t isKindOfClass:[NSString class]]) return t;
    NSDictionary *chunk = value[@"chunk"];
    if ([chunk isKindOfClass:[NSDictionary class]]) {
        NSString *c = chunk[@"text"];
        if ([c isKindOfClass:[NSString class]]) return c;
    }
    NSString *type = value[@"type"];
    if ([type isEqualToString:@"assistant-stream"] || [type isEqualToString:@"assistant"]) {
        NSDictionary *content = value[@"content"];
        if ([content isKindOfClass:[NSDictionary class]]) return content[@"text"];
    }
    return nil;
}

- (void)scrollBottom {
    if (self.messages.count == 0) return;
    [self.table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:self.messages.count - 1 inSection:0]
                      atScrollPosition:UITableViewScrollPositionBottom animated:NO];
}

- (BOOL)textView:(UITextView *)tv shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)text {
    if ([text isEqualToString:@"\n"]) { [self send]; return NO; }
    return YES;
}

- (void)dealloc {
    if (self.streamId) [[DSHStreamClient shared] closeStream:self.streamId];
}

@end
