/*
 * DSHCellFactory — 消息气泡工厂。
 * 复刻 DSH 官方 Web UI 的消息组件：UserBubble / AssistantMarkdown /
 * ReasoningRow（思考折叠）/ ToolRow（工具卡）/ AskQuestionCard（提问）/
 * 审批卡 / 计划 chip / 子智能体分组。
 */
#import "DSHCellFactory.h"
#import <QuartzCore/QuartzCore.h>

@interface DSHBubbleCell : UITableViewCell
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, strong) UILabel *body;
@property (nonatomic, strong) UIView *box;
@property (nonatomic, strong) NSLayoutConstraint *boxLead;
@property (nonatomic, strong) NSLayoutConstraint *boxTrail;
@end

@implementation DSHBubbleCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
    self = [super initWithStyle:style reuseIdentifier:rid];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _box = [[UIView alloc] initWithFrame:CGRectZero];
        _box.translatesAutoresizingMaskIntoConstraints = NO;
        _box.layer.cornerRadius = 16;
        _box.layer.cornerCurve = kCACornerCurveContinuous;
        [self.contentView addSubview:_box];

        _badge = [[UILabel alloc] initWithFrame:CGRectZero];
        _badge.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        _badge.translatesAutoresizingMaskIntoConstraints = NO;
        [_box addSubview:_badge];

        _body = [[UILabel alloc] initWithFrame:CGRectZero];
        _body.numberOfLines = 0;
        _body.font = [UIFont systemFontOfSize:15];
        _body.translatesAutoresizingMaskIntoConstraints = NO;
        [_box addSubview:_body];

        _boxLead = [_box.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:12];
        _boxTrail = [_box.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12];
        [NSLayoutConstraint activateConstraints:@[
            _boxLead, _boxTrail,
            [_box.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [_box.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
            [_badge.topAnchor constraintEqualToAnchor:_box.topAnchor constant:8],
            [_badge.leadingAnchor constraintEqualToAnchor:_box.leadingAnchor constant:12],
            [_badge.trailingAnchor constraintEqualToAnchor:_box.trailingAnchor constant:-12],
            [_body.topAnchor constraintEqualToAnchor:_badge.bottomAnchor constant:4],
            [_body.leadingAnchor constraintEqualToAnchor:_box.leadingAnchor constant:12],
            [_body.trailingAnchor constraintEqualToAnchor:_box.trailingAnchor constant:-12],
            [_body.bottomAnchor constraintEqualToAnchor:_box.bottomAnchor constant:-10],
        ]];
    }
    return self;
}
@end

@implementation DSHCellFactory

+ (UIColor *)accent { return [UIColor colorWithRed:65/255.0 green:118/255.0 blue:230/255.0 alpha:1.0]; }

+ (UITableViewCell *)cellForMessage:(DSHMessage *)msg inTableView:(UITableView *)tv {
    NSString *type = msg.type ?: @"";
    NSString *rid = [@"msg-" stringByAppendingString:type];
    DSHBubbleCell *cell = [tv dequeueReusableCellWithIdentifier:rid];
    if (!cell) cell = [[DSHBubbleCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rid];

    BOOL user = [type isEqualToString:@"user"];
    NSString *badge = @"";
    UIColor *bg, *fg, *badgeColor;
    if (user) {
        badge = @""; bg = [self accent]; fg = [UIColor whiteColor]; badgeColor = [UIColor clearColor];
    } else if ([type isEqualToString:@"reasoning"] || [type isEqualToString:@"thinking"]) {
        badge = @"思考"; bg = [[UIColor colorWithRed:0.55 green:0.45 blue:0.75 alpha:1.0] colorWithAlphaComponent:0.20];
        fg = [UIColor colorWithWhite:0.78 alpha:1.0]; badgeColor = [UIColor colorWithRed:0.75 green:0.65 blue:0.95 alpha:1.0];
    } else if ([type isEqualToString:@"tool"] || [type isEqualToString:@"tool_call"] || [type isEqualToString:@"toolCall"]) {
        badge = @"工具"; bg = [[UIColor colorWithRed:0.30 green:0.55 blue:0.45 alpha:1.0] colorWithAlphaComponent:0.20];
        fg = [UIColor colorWithRed:0.70 green:0.90 blue:0.75 alpha:1.0]; badgeColor = [UIColor colorWithRed:0.55 green:0.85 blue:0.65 alpha:1.0];
    } else if ([type isEqualToString:@"ask"] || [type isEqualToString:@"question"]) {
        badge = @"提问"; bg = [[UIColor colorWithRed:0.85 green:0.65 blue:0.30 alpha:1.0] colorWithAlphaComponent:0.16];
        fg = [UIColor colorWithRed:1.0 green:0.88 blue:0.65 alpha:1.0]; badgeColor = [UIColor colorWithRed:1.0 green:0.80 blue:0.45 alpha:1.0];
    } else if ([type isEqualToString:@"approval"]) {
        badge = @"等待审批"; bg = [[UIColor colorWithRed:0.85 green:0.45 blue:0.35 alpha:1.0] colorWithAlphaComponent:0.16];
        fg = [UIColor colorWithRed:1.0 green:0.78 blue:0.70 alpha:1.0]; badgeColor = [UIColor colorWithRed:1.0 green:0.60 blue:0.50 alpha:1.0];
    } else if ([type isEqualToString:@"plan"]) {
        badge = @"计划"; bg = [[UIColor colorWithRed:0.35 green:0.50 blue:0.85 alpha:1.0] colorWithAlphaComponent:0.18];
        fg = [UIColor colorWithWhite:0.88 alpha:1.0]; badgeColor = [UIColor colorWithRed:0.55 green:0.70 blue:1.0 alpha:1.0];
    } else if ([type isEqualToString:@"subagent"] || [type isEqualToString:@"sub-agent"]) {
        badge = @"子智能体"; bg = [[UIColor colorWithRed:0.45 green:0.40 blue:0.65 alpha:1.0] colorWithAlphaComponent:0.18];
        fg = [UIColor colorWithWhite:0.85 alpha:1.0]; badgeColor = [UIColor colorWithRed:0.70 green:0.65 blue:0.95 alpha:1.0];
    } else {
        badge = @""; bg = [UIColor colorWithRed:0.14 green:0.16 blue:0.20 alpha:1.0];
        fg = [UIColor colorWithWhite:0.92 alpha:1.0]; badgeColor = [UIColor clearColor];
    }

    cell.box.backgroundColor = bg;
    cell.body.textColor = fg;
    cell.body.text = msg.text.length ? msg.text : @"…";
    cell.badge.text = badge;
    cell.badge.textColor = badgeColor;
    cell.badge.hidden = badge.length == 0;

    cell.boxLead.priority = user ? 250 : 999;
    cell.boxTrail.priority = user ? 999 : 250;
    return cell;
}

@end
