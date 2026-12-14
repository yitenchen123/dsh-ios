/*
 * DSHSessionStore — 领域层：聚合 workspace/follow + session/list + session/page。
 * 所有 RPC 在子线程发，结果回主线程给 UI。
 */
#import "DSHSessionStore.h"
#import "DSHRpcClient.h"
#import "DSHModels.h"

@implementation DSHSessionStore

+ (instancetype)shared {
    static DSHSessionStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

// session/list -> NSArray<DSHSession*>（按 updatedAt 倒序）。
- (NSArray<DSHSession *> *)fetchSessions:(NSError **)error {
    NSError *err = nil;
    id value = [[DSHRpcClient shared] callEndpoint:@"session/list" payload:@{} error:&err];
    if (err) { if (error) *error = err; return @[]; }
    NSArray *items = nil;
    if ([value isKindOfClass:[NSDictionary class]]) items = value[@"items"];
    else if ([value isKindOfClass:[NSArray class]]) items = value;
    if (![items isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<DSHSession *> *out = [NSMutableArray array];
    for (NSDictionary *d in items) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        DSHSession *s = [[DSHSession alloc] init];
        s.sessionId = d[@"sessionId"] ?: d[@"id"] ?: @"";
        s.title = d[@"title"] ?: d[@"name"] ?: @"新会话";
        NSNumber *ts = d[@"updatedAt"];
        if ([ts isKindOfClass:[NSNumber class]] && ts.doubleValue > 1e9) {
            s.updatedAt = [NSDate dateWithTimeIntervalSince1970:ts.doubleValue / 1000.0];
        }
        s.running = [d[@"running"] boolValue];
        // projections 里可能有 awaitingApproval / awaitingAnswer 状态。
        NSDictionary *p = d[@"projections"];
        if ([p isKindOfClass:[NSDictionary class]]) {
            s.awaitingApproval = [p[@"awaitingApproval"] boolValue];
            s.awaitingAnswer = [p[@"awaitingAnswer"] boolValue];
        }
        [out addObject:s];
    }
    [out sortUsingComparator:^NSComparisonResult(DSHSession *a, DSHSession *b) {
        return [b.updatedAt compare:a.updatedAt];
    }];
    return out;
}

// session/page -> NSArray<DSHMessage*>。
- (NSArray<DSHMessage *> *)fetchMessagesForSession:(NSString *)sessionId error:(NSError **)error {
    if (!sessionId.length) return @[];
    NSDictionary *payload = @{
        @"address": @{ @"kind": @"session", @"sessionId": sessionId },
        @"maxMessages": @(200),
    };
    NSError *err = nil;
    id value = [[DSHRpcClient shared] callEndpoint:@"session/page" payload:payload error:&err];
    if (err) { if (error) *error = err; return @[]; }
    NSArray *records = nil;
    if ([value isKindOfClass:[NSDictionary class]]) records = value[@"records"];
    if (![records isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<DSHMessage *> *out = [NSMutableArray array];
    for (NSDictionary *r in records) {
        NSDictionary *ev = [r isKindOfClass:[NSDictionary class]] ? r[@"event"] : nil;
        if (![ev isKindOfClass:[NSDictionary class]]) continue;
        DSHMessage *m = [[DSHMessage alloc] init];
        m.type = ev[@"type"] ?: @"";
        m.seq = [ev[@"seq"] respondsToSelector:@selector(integerValue)] ? [ev[@"seq"] integerValue] : 0;
        m.raw = ev;
        NSDictionary *data = ev[@"data"];
        m.text = [self extractText:data] ?: @"";
        [out addObject:m];
    }
    return out;
}

// 从 event.data 里尽力抽文本（不同事件结构略不同）。
- (NSString *)extractText:(id)data {
    if ([data isKindOfClass:[NSString class]]) return data;
    if (![data isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = (NSDictionary *)data;
    // 常见：{content:[{type:text,text:...}]} 或 {text:...} 或 {message:{content:...}}
    id content = d[@"content"];
    if ([content isKindOfClass:[NSArray class]]) {
        NSMutableString *s = [NSMutableString string];
        for (id block in content) {
            if ([block isKindOfClass:[NSDictionary class]] && [block[@"type"] isEqualToString:@"text"]) {
                [s appendString:block[@"text"] ?: @""];
            } else if ([block isKindOfClass:[NSString class]]) {
                [s appendString:block];
            }
        }
        if (s.length) return s;
    }
    if ([d[@"text"] isKindOfClass:[NSString class]]) return d[@"text"];
    NSDictionary *msg = d[@"message"];
    if ([msg isKindOfClass:[NSDictionary class]]) return [self extractText:msg];
    return nil;
}

// 发送一条用户消息。
- (BOOL)sendPrompt:(NSString *)text toSession:(NSString *)sessionId error:(NSError **)error {
    if (!text.length) return NO;
    NSDictionary *payload = @{
        @"requestId": [[NSUUID UUID] UUIDString],
        @"sessionId": sessionId,
        @"mode": @"queue",
        @"content": @[ @{ @"type": @"text", @"text": text } ],
    };
    id value = [[DSHRpcClient shared] callEndpoint:@"session/prompt" payload:payload error:error];
    return value != nil;
}

@end
