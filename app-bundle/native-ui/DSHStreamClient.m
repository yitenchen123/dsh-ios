/*
 * DSHStreamClient — DSH TypERT 流式通道（WebSocket /api/remote.mux）。
 *
 * 帧格式（来自规划调研，真机可校）：
 *   发送 open: {"type":"open","streamId":"<uuid>","endpoint":"session/follow","payload":{...}}
 *   接收 item: {"type":"item","streamId":"...","value":{...}}
 *   接收 end : {"type":"end","streamId":"..."}
 *   接收 error: {"type":"error","streamId":"...","error":{...}}
 *
 * 认证依赖 DSHRpcClient 握手后写入的 v2 cookie（NSURLSession shared cookie storage）。
 */
#import "DSHStreamClient.h"
#import "DSHTransport.h"
#import <uuid/uuid.h>

@interface DSHStreamClient () <NSURLSessionWebSocketDelegate>
@property (nonatomic, strong) NSURLSessionWebSocketTask *socket;
@property (nonatomic, strong) NSMutableDictionary<NSString *, void (^)(NSDictionary *, BOOL)> *handlers;
@property (nonatomic, assign) BOOL connecting;
@end

@implementation DSHStreamClient

+ (instancetype)shared {
    static DSHStreamClient *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) _handlers = [NSMutableDictionary dictionary];
    return self;
}

- (NSString *)uuid {
    uuid_t raw; uuid_generate(raw);
    char s[37]; uuid_unparse_lower(raw, s);
    return [NSString stringWithUTF8String:s];
}

- (void)connectIfNeeded {
    if (self.socket && self.socket.state == NSURLSessionTaskStateRunning) return;
    if (self.connecting) return;
    self.connecting = YES;
    NSString *base = [DSHTransport shared].baseURL.absoluteString;
    NSString *ws = [base stringByReplacingOccurrencesOfString:@"http:" withString:@"ws:"];
    ws = [ws stringByAppendingString:@"/api/remote.mux"];
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:ws]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10.0];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                          delegate:self delegateQueue:nil];
    self.socket = [session webSocketTaskWithRequest:req];
    [self.socket resume];
    [self listen];
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
   didOpenWithProtocol:(NSString *)protocol {
    self.connecting = NO;
}
- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
   didCloseWithCode:(NSURLSessionWebSocketCloseCode)code reason:(NSData *)reason {
    self.connecting = NO;
    self.socket = nil;
}

- (void)listen {
    __weak typeof(self) weakSelf = self;
    [self.socket receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *msg, NSError *err) {
        if (err) { weakSelf.connecting = NO; weakSelf.socket = nil; return; }
        NSString *text = msg.string;
        if (text) {
            NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *frame = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
            [weakSelf dispatchFrame:frame];
        }
        [weakSelf listen];  // 继续下一条
    }];
}

- (void)dispatchFrame:(NSDictionary *)frame {
    if (![frame isKindOfClass:[NSDictionary class]]) return;
    NSString *sid = frame[@"streamId"];
    if (!sid) return;
    void (^h)(NSDictionary *, BOOL) = self.handlers[sid];
    if (!h) return;
    NSString *type = frame[@"type"];
    if ([type isEqualToString:@"item"]) {
        h(frame[@"value"], NO);
    } else if ([type isEqualToString:@"end"]) {
        h(nil, YES);
        [self.handlers removeObjectForKey:sid];
    } else if ([type isEqualToString:@"error"]) {
        h(@{ @"_error": frame[@"error"] ?: @{} }, YES);
        [self.handlers removeObjectForKey:sid];
    }
}

- (NSString *)openEndpoint:(NSString *)endpoint
                   payload:(NSDictionary *)payload
                   onValue:(void (^)(NSDictionary *value, BOOL done))onValue {
    [self connectIfNeeded];
    NSString *sid = [self uuid];
    if (onValue) self.handlers[sid] = onValue;
    NSMutableDictionary *frame = [NSMutableDictionary dictionary];
    frame[@"type"] = @"open";
    frame[@"streamId"] = sid;
    frame[@"endpoint"] = endpoint;
    frame[@"payload"] = payload ?: @{};
    NSData *data = [NSJSONSerialization dataWithJSONObject:frame options:0 error:nil];
    __weak typeof(self) weakSelf = self;
    [self.socket sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithData:data]
           completionHandler:^(NSError *err) {
        if (err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                void (^h)(NSDictionary *, BOOL) = weakSelf.handlers[sid];
                if (h) h(@{ @"_error": @{ @"message": err.localizedDescription } }, YES);
                [weakSelf.handlers removeObjectForKey:sid];
            });
        }
    }];
    return sid;
}

- (void)closeStream:(NSString *)streamId {
    if (!streamId) return;
    [self.handlers removeObjectForKey:streamId];
}

@end
