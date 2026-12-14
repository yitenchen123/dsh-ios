/*
 * DSHStreamClient — DSH TypERT 流式通道（WebSocket /api/remote.mux）。见 .m。
 */
#import <Foundation/Foundation.h>

@interface DSHStreamClient : NSObject
+ (instancetype)shared;
- (void)connectIfNeeded;
// 打开一个流；onValue 每次帧回调（value，done=YES 表示结束/出错）。返回 streamId。
- (NSString *)openEndpoint:(NSString *)endpoint
                   payload:(NSDictionary *)payload
                   onValue:(void (^)(NSDictionary *value, BOOL done))onValue;
- (void)closeStream:(NSString *)streamId;
@end
