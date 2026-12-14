/*
 * DSHCellFactory — 消息气泡工厂（对齐 DSH 官方 Web UI 的 UserBubble / AssistantMarkdown /
 * ReasoningRow / ToolRow / AskQuestionCard / 审批 / 计划 / 子智能体）。
 */
#import <UIKit/UIKit.h>
#import "DSHModels.h"

@interface DSHCellFactory : NSObject
+ (UITableViewCell *)cellForMessage:(DSHMessage *)msg inTableView:(UITableView *)tv;
@end
