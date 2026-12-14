/*
 * DSHTransport — 原生界面与本机 DSH 引擎之间的传输底座。
 *
 * 职责：
 *  1) 运行时从 daemon 状态文件读 port/token（动态端口避开 3080 冲突），
 *     读不到回退到编译期常量，绝不因为状态文件缺失而无法连接。
 *  2) App 启动时后台异步拉起 daemon（复用 setuid helper，fire-and-forget，
 *     不 waitpid、不阻塞主线程、不写 $DSH_HOME）。
 *  3) 提供 baseURL，供 RPC 客户端与导入上传复用。
 *
 * 与手机操控内核完全无关；只读状态文件，零写入用户数据。
 */
#import <Foundation/Foundation.h>

@interface DSHTransport : NSObject
+ (instancetype)shared;
- (NSString *)port;
- (NSString *)token;
- (NSURL *)baseURL;             // http://127.0.0.1:<port>
- (NSURL *)rootURLWithToken;    // http://127.0.0.1:<port>/?token=<token>
- (void)ensureDaemonInBackground;
@end
