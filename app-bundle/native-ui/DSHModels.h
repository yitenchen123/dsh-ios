/*
 * DSHModels — 原生界面的领域模型（对应 DSH TypERT RPC 的返回值）。
 */
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface DSHWorkspace : NSObject
@property (nonatomic, copy) NSString *workspaceId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) NSArray<NSString *> *sessionIds;
@end

@interface DSHSession : NSObject
@property (nonatomic, copy) NSString *sessionId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSDate *updatedAt;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) BOOL awaitingApproval;
@property (nonatomic, assign) BOOL awaitingAnswer;
@property (nonatomic, copy) NSString *workspaceId;
@end

// 一条消息事件（session/page 返回的 records[].event，或 session/follow 的增量）。
@interface DSHMessage : NSObject
@property (nonatomic, copy) NSString *type;      // user / assistant / tool / reasoning / ...
@property (nonatomic, assign) NSInteger seq;
@property (nonatomic, copy) NSString *text;      // 文本正文（Markdown 原文）
@property (nonatomic, strong, nullable) NSDictionary *raw;
@end

NS_ASSUME_NONNULL_END
