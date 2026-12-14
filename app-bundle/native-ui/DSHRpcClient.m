/*
 * DSHRpcClient — 用 OC 复刻 DSH Web 前端的 TypERT RPC 一元通道。
 *
 * 线格式（已从 client.browser.js 逐字核实）：
 *   POST /api/<endpoint>
 *   body: {"type":"client-request","rpcId":"<uuid>","method":"<ns>/<method>","payload":{...}}
 *   resp: {"type":"server-response","rpcId":"...","result":{"ok":true,"value":...}
 *                                                    |{"ok":false,"error":{...}}}
 *
 * 认证握手（已从 browser-auth.ts 逐字核实）：
 *   1) GET /?token=<launchToken>  -> 303 + Set-Cookie(dsh-auth-<host>, v1)
 *   2) GET /connect?token=<launchToken>&interactions=answer -> 302 + Set-Cookie(v2)
 *   3) 后续 api 路径自动带 v2 cookie，principal = owner（owner-only 路由放行）。
 *   用独立 NSHTTPCookieStorage + 关闭自动重定向，确保拿到 Set-Cookie 而不跟到 mux。
 */
#import "DSHRpcClient.h"
#import "DSHTransport.h"
#import <uuid/uuid.h>

@interface DSHRpcClient () <NSURLSessionDelegate>
@property (nonatomic, strong) NSURLSession *handshakeSession;
@property (nonatomic, strong) NSHTTPCookieStorage *cookieJar;
@property (nonatomic, assign) BOOL ready;
@end

@implementation DSHRpcClient

+ (instancetype)shared {
    static DSHRpcClient *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;
        cfg.URLCache = nil;
        cfg.timeoutIntervalForRequest = 8.0;
        _handshakeSession = [NSURLSession sessionWithConfiguration:cfg
                                                         delegate:self
                                                    delegateQueue:nil];
        _ready = NO;
    }
    return self;
}

// 关闭自动重定向：握手只需要 303/302 响应头里的 Set-Cookie，不跟到 ./ 或 mux。
- (NSURLRequest *)connection:(NSURLConnection *)connection
             willSendRequest:(NSURLRequest *)request
            redirectResponse:(NSURLResponse *)redirectResponse {
    return nil;
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    completionHandler(nil);  // 不跟随；cookie 已从 response 写入 storage
}

- (void)reset {
    @synchronized (self) {
        for (NSHTTPCookie *c in [[NSHTTPCookieStorage sharedHTTPCookieStorage] cookies]) {
            if ([c.domain containsString:@"127.0.0.1"] || [c.domain containsString:@"localhost"]) {
                [[NSHTTPCookieStorage sharedHTTPCookieStorage] deleteCookie:c];
            }
        }
        self.ready = NO;
    }
}

// 同步握手（在子线程调用）。两步都拿 Set-Cookie；cookie 存进 sharedStorage 后，
// 一元 RPC 用的 sharedSession 会自动带。
- (BOOL)handshake {
    DSHTransport *t = [DSHTransport shared];
    NSString *token = t.token;
    NSString *base = t.baseURL.absoluteString;

    // 1) GET /?token=
    NSString *root = [NSString stringWithFormat:@"%@/?token=%@", base, token];
    if (![self grabCookieFrom:root]) return NO;
    // 2) GET /connect?token=&interactions=answer
    NSString *conn = [NSString stringWithFormat:@"%@/connect?token=%@&interactions=answer", base, token];
    if (![self grabCookieFrom:conn]) return NO;

    self.ready = YES;
    return YES;
}

- (BOOL)grabCookieFrom:(NSString *)urlString {
    NSURL *u = [NSURL URLWithString:urlString];
    if (!u) return NO;
    __block NSHTTPURLResponse *resp = nil;
    __block NSError *err = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [self.handshakeSession dataTaskWithURL:u
        completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            resp = (NSHTTPURLResponse *)r;
            err = e;
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
    // 303/302 都算了：Set-Cookie 已由 URLSession 写入 sharedStorage。
    if (err && !resp) return NO;
    NSInteger code = resp.statusCode;
    if (code >= 200 && code < 400) return YES;
    return NO;
}

- (void)ensureReadyWithCompletion:(void (^)(BOOL ok))completion {
    if (self.ready) { if (completion) completion(YES); return; }
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = [self handshake];
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(ok); });
    });
}

- (NSString *)uuid {
    uuid_t raw; uuid_generate(raw);
    char s[37]; uuid_unparse_lower(raw, s);
    return [NSString stringWithUTF8String:s];
}

// 一元 RPC：同步（子线程调用），返回 value 或 nil（错误写到 error 指针）。
- (id)callEndpoint:(NSString *)endpoint
           payload:(NSDictionary *)payload
             error:(NSError **)error {
    if (!self.ready) {
        if (![self handshake]) {
            if (error) *error = [NSError errorWithDomain:@"DSHRpc" code:-1
                userInfo:@{NSLocalizedDescriptionKey:@"握手失败"}];
            return nil;
        }
    }
    NSString *url = [NSString stringWithFormat:@"%@/api/%@",
                     [DSHTransport shared].baseURL.absoluteString, endpoint];
    NSMutableDictionary *msg = [NSMutableDictionary dictionary];
    msg[@"type"] = @"client-request";
    msg[@"rpcId"] = [self uuid];
    msg[@"method"] = endpoint;
    msg[@"payload"] = payload ?: @{};

    NSData *body = [NSJSONSerialization dataWithJSONObject:msg options:0 error:nil];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30.0];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    req.HTTPBody = body;

    __block NSData *data = nil;
    __block NSURLResponse *resp = nil;
    __block NSError *netErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            data = d; resp = r; netErr = e;
            dispatch_semaphore_signal(sem);
        }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)));
    if (netErr || !data) {
        if (error) *error = netErr;
        return nil;
    }
    NSDictionary *top = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![top isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *result = top[@"result"];
    if (![result isKindOfClass:[NSDictionary class]]) return nil;
    if ([result[@"ok"] boolValue]) return result[@"value"];
    NSDictionary *errInfo = result[@"error"] ?: @{};
    if (error) *error = [NSError errorWithDomain:@"DSHRpc" code:-2
        userInfo:@{NSLocalizedDescriptionKey: errInfo[@"message"] ?: @"RPC 错误", @"info": errInfo}];
    return nil;
}

@end
