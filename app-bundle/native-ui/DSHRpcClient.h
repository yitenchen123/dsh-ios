/*
 * DSHRpcClient — DSH TypERT RPC 一元通道。
 *
 * 线格式（已从 client.browser.js 核实）：
 *   POST /api/<endpoint>
 *   body: {"type":"client-request","rpcId":"<uuid>","method":"<ns>/<method>","payload":{}}
 *   resp: {"type":"server-response","rpcId":"...","result":{"ok":true,"value":...}}
 *
 * 认证：GET /?token= -> 303+cookie，GET /connect?token=&interactions=answer -> 302+cookie，
 * 之后 api 路径自动带 v2 cookie（owner 身份）。见 .m。
 */
#import <Foundation/Foundation.h>

@interface DSHRpcClient : NSObject
+ (instancetype)shared;
- (void)reset;
- (BOOL)handshake;   // 同步，子线程调用
- (void)ensureReadyWithCompletion:(void (^)(BOOL ok))completion;
// 同步一元调用，子线程调用；返回 value，失败返回 nil 并写 error。
- (id)callEndpoint:(NSString *)endpoint payload:(NSDictionary *)payload error:(NSError **)error;
@end
