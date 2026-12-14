/*
 * DSHSessionStore — 领域层：workspace/follow + session/list + session/page + prompt。
 */
#import <Foundation/Foundation.h>
#import "DSHModels.h"

@interface DSHSessionStore : NSObject
+ (instancetype)shared;
- (NSArray<DSHSession *> *)fetchSessions:(NSError **)error;
- (NSArray<DSHMessage *> *)fetchMessagesForSession:(NSString *)sessionId error:(NSError **)error;
- (BOOL)sendPrompt:(NSString *)text toSession:(NSString *)sessionId error:(NSError **)error;
@end
