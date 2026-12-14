/*
 * DSHImportVC — 1:1 复刻官方「导入 DeepSeek 会话」Modal。
 *
 * 文案对齐 dsh-deepseek-chat-import/locale/zh.json：
 *   导入 DeepSeek 会话记录 / 导出文件 / 选择文件… / 工作区 / 选择工作区 / 取消 / 导入 / 完成
 *
 * 流程（已从源码核实）：
 *   1) UIDocumentPicker 选 deepseek_data-*.zip
 *   2) workspace/follow stream 拿工作区 baseline（首帧 items[].workspaceId/title）
 *   3) deepseekChatImport/limits 取 maxUploadBytes（可选预检）
 *   4) POST /api/deepseek-chat-import/archive?workspaceId=<id>
 *      Content-Type: application/octet-stream，body=ZIP 字节
 *      返回 x-ndjson：{type:progress,done,total} + {type:outcome,outcome:{ok,value}}
 *   5) 完成提示，关闭后会话列表刷新（session/list 实时读盘）
 *
 * 认证：DSHRpcClient 握手后的 v2 cookie（owner）。构建期已把插件 insert 进
 * 打包 patch（运行时零写入 $DSH_HOME）。
 */
#import "DSHImportVC.h"
#import "DSHRpcClient.h"
#import "DSHTransport.h"
#import "DSHStreamClient.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface DSHImportVC () <UIDocumentPickerDelegate, NSURLSessionDataDelegate>
@property (nonatomic, strong) NSURL *zipURL;
@property (nonatomic, copy) NSString *workspaceId;
@property (nonatomic, strong) NSArray<NSDictionary *> *workspaces;
@property (nonatomic, strong) UILabel *fileLabel;
@property (nonatomic, strong) UILabel *wsLabel;
@property (nonatomic, strong) UIButton *importBtn;
@property (nonatomic, strong) UIProgressView *progress;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL importing;
@end

@implementation DSHImportVC

- (UIColor *)accent { return [UIColor colorWithRed:65/255.0 green:118/255.0 blue:230/255.0 alpha:1.0]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"导入 DeepSeek 会话";
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"取消" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(cancel)];
    CGFloat w = self.view.bounds.size.width;

    UILabel *intro = [[UILabel alloc] initWithFrame:CGRectMake(20, 24, w - 40, 60)];
    intro.text = @"从 DeepSeek 官网或 App 导出历史对话压缩包（deepseek_data-*.zip），导入后可以接着聊。";
    intro.textColor = [UIColor colorWithWhite:0.7 alpha:1.0];
    intro.font = [UIFont systemFontOfSize:14];
    intro.numberOfLines = 0;
    [self.view addSubview:intro];

    // 导出文件说明 + 选择文件
    UILabel *fTitle = [[UILabel alloc] initWithFrame:CGRectMake(20, 96, w - 40, 20)];
    fTitle.text = @"导出文件"; fTitle.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    fTitle.font = [UIFont systemFontOfSize:12];
    [self.view addSubview:fTitle];

    UIButton *pick = [UIButton buttonWithType:UIButtonTypeSystem];
    pick.frame = CGRectMake(20, 122, w - 40, 44);
    [pick setTitle:@"选择文件…" forState:UIControlStateNormal];
    pick.tintColor = [self accent];
    pick.backgroundColor = [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0];
    pick.layer.cornerRadius = 12;
    [pick addTarget:self action:@selector(pickFile) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:pick];

    self.fileLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 172, w - 40, 20)];
    self.fileLabel.text = @"未选择文件";
    self.fileLabel.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
    self.fileLabel.font = [UIFont systemFontOfSize:12];
    [self.view addSubview:self.fileLabel];

    // 工作区
    UILabel *wsTitle = [[UILabel alloc] initWithFrame:CGRectMake(20, 210, w - 40, 20)];
    wsTitle.text = @"工作区"; wsTitle.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    wsTitle.font = [UIFont systemFontOfSize:12];
    [self.view addSubview:wsTitle];

    self.wsLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 236, w - 40, 44)];
    self.wsLabel.text = @"选择工作区";
    self.wsLabel.textColor = [UIColor whiteColor];
    self.wsLabel.font = [UIFont systemFontOfSize:15];
    self.wsLabel.userInteractionEnabled = YES;
    self.wsLabel.backgroundColor = [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0];
    self.wsLabel.layer.cornerRadius = 12;
    [self.view addSubview:self.wsLabel];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(pickWorkspace)];
    [self.wsLabel addGestureRecognizer:tap];

    // 进度
    self.progress = [[UIProgressView alloc] initWithFrame:CGRectMake(20, 300, w - 40, 6)];
    self.progress.progressTintColor = [self accent];
    self.progress.progress = 0;
    [self.view addSubview:self.progress];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 316, w - 40, 40)];
    self.statusLabel.text = @"";
    self.statusLabel.textColor = [UIColor colorWithWhite:0.6 alpha:1.0];
    self.statusLabel.font = [UIFont systemFontOfSize:13];
    self.statusLabel.numberOfLines = 0;
    [self.view addSubview:self.statusLabel];

    self.importBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.importBtn.frame = CGRectMake(20, self.view.bounds.size.height - 100, w - 40, 46);
    [self.importBtn setTitle:@"导入" forState:UIControlStateNormal];
    self.importBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    self.importBtn.tintColor = [UIColor whiteColor];
    self.importBtn.backgroundColor = [self accent];
    self.importBtn.layer.cornerRadius = 12;
    [self.importBtn addTarget:self action:@selector(doImport) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.importBtn];

    [self loadWorkspaces];
}

#pragma mark - 工作区列表（workspace/follow stream）
- (void)loadWorkspaces {
    __weak typeof(self) weakSelf = self;
    [[DSHRpcClient shared] ensureReadyWithCompletion:^(BOOL ok) {
        typeof(self) self = weakSelf;
        if (!self) return;
        NSDictionary *payload = @{};
        [[DSHStreamClient shared] openEndpoint:@"workspace/follow" payload:payload
            onValue:^(NSDictionary *value, BOOL done) {
                typeof(self) self = weakSelf;
                if (!self || done) return;
                id items = value[@"items"];
                if (![items isKindOfClass:[NSArray class]]) {
                    // 首帧可能是 {baseline:{value:{items:[...]}}}
                    NSDictionary *baseline = value[@"baseline"];
                    id bv = baseline[@"value"];
                    if ([bv isKindOfClass:[NSDictionary class]]) items = bv[@"items"];
                }
                if (![items isKindOfClass:[NSArray class]]) return;
                NSMutableArray *ws = [NSMutableArray array];
                for (NSDictionary *d in items) {
                    if (![d isKindOfClass:[NSDictionary class]]) continue;
                    NSString *wid = d[@"workspaceId"] ?: d[@"id"];
                    if (!wid) continue;
                    [ws addObject:@{ @"id": wid, @"title": d[@"title"] ?: wid }];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    typeof(self) self = weakSelf;
                    self.workspaces = ws;
                    if (ws.count == 1) {
                        self.workspaceId = ws[0][@"id"];
                        self.wsLabel.text = ws[0][@"title"];
                    }
                });
            }];
    }];
}

- (void)pickWorkspace {
    if (!self.workspaces.count) { self.statusLabel.text = @"工作区还没加载出来，稍后再试"; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"选择工作区"
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *ws in self.workspaces) {
        [ac addAction:[UIAlertAction actionWithTitle:ws[@"title"] style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *a) {
                self.workspaceId = ws[@"id"];
                self.wsLabel.text = ws[@"title"];
            }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - 选文件
- (void)pickFile {
    if (@available(iOS 14.0, *)) {
        UTType *zip = [UTType typeWithIdentifier:@"public.zip-archive"]
                      ?: [UTType typeWithIdentifier:@"public.data"];
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[zip] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    } else {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.archive"] inMode:UIDocumentPickerModeImport];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (!urls.count) return;
    self.zipURL = urls[0];
    self.fileLabel.text = self.zipURL.lastPathComponent;
}

#pragma mark - 导入（POST + NDJSON）
- (void)doImport {
    if (!self.zipURL) { self.statusLabel.text = @"请先选择导出文件"; return; }
    if (!self.workspaceId) { self.statusLabel.text = @"请选择工作区"; return; }
    if (self.importing) return;
    self.importing = YES;
    self.importBtn.enabled = NO;
    self.statusLabel.text = @"上传中…";
    self.progress.progress = 0;

    NSData *zip = [NSData dataWithContentsOfURL:self.zipURL];
    if (!zip) { self.statusLabel.text = @"读取文件失败"; self.importing = NO; self.importBtn.enabled = YES; return; }

    NSString *port = [DSHTransport shared].port;
    NSString *url = [NSString stringWithFormat:@"http://127.0.0.1:%@/api/deepseek-chat-import/archive?workspaceId=%@",
                     port, self.workspaceId];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:120.0];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = zip;

    __weak typeof(self) weakSelf = self;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                          delegate:self delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            typeof(self) self = weakSelf;
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.statusLabel.text = [NSString stringWithFormat:@"导入失败：%@", err.localizedDescription];
                    self.importing = NO; self.importBtn.enabled = YES;
                });
                return;
            }
            NSHTTPURLResponse *hr = (NSHTTPURLResponse *)resp;
            if (hr.statusCode != 200) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.statusLabel.text = [NSString stringWithFormat:@"导入失败：HTTP %ld（插件未启用？）", (long)hr.statusCode];
                    self.importing = NO; self.importBtn.enabled = YES;
                });
                return;
            }
            [self parseNDJSON:data];
        }];
    [task resume];
}

// 累积 NDJSON 缓冲，逐行解析进度（data delegate 需要流式；这里简化为完成后解析）。
- (void)parseNDJSON:(NSData *)data {
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSArray *lines = [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    __weak typeof(self) weakSelf = self;
    BOOL ok = NO;
    for (NSString *line in lines) {
        if (!line.length) continue;
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
                                                          options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) continue;
        NSString *type = j[@"type"];
        if ([type isEqualToString:@"progress"]) {
            NSNumber *done = j[@"done"], *total = j[@"total"];
            float p = (total.floatValue > 0) ? done.floatValue / total.floatValue : 0;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                self.progress.progress = p;
                self.statusLabel.text = [NSString stringWithFormat:@"导入 %@/%@", done, total];
            });
        } else if ([type isEqualToString:@"outcome"]) {
            NSDictionary *o = j[@"outcome"];
            ok = [o[@"ok"] boolValue];
        } else if ([type isEqualToString:@"failure"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) self = weakSelf;
                self.statusLabel.text = [NSString stringWithFormat:@"导入失败：%@", j[@"message"] ?: @"未知原因"];
            });
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        self.importing = NO;
        self.importBtn.enabled = YES;
        self.progress.progress = ok ? 1.0 : self.progress.progress;
        if (ok) {
            self.statusLabel.text = @"完成";
            [self.importBtn setTitle:@"完成" forState:UIControlStateNormal];
        } else if (![self.statusLabel.text containsString:@"失败"]) {
            self.statusLabel.text = @"导入结束，但未确认结果";
        }
    });
}

- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }

@end
