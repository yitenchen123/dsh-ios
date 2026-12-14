/*
 * DSHAppGroupStore — App 与 Widget/Live Activity 之间的共享容器桥。
 *
 * 用 App Group (group.dev.airdevs.dsh) 的 shared container 交换进度快照，
 * 供 Swift 侧 Live Activity / Widget 读取；写入用原子写， Darwin 通知唤醒。
 * 这是本地可编的 OC 部分；Swift 侧在 CI 编译（见 DSHLiveActivity.swift）。
 */
#import "DSHAppGroupStore.h"

static NSString *const kGroup = @"group.dev.airdevs.dsh";
static NSString *const kSnapFile = @"live-snapshot.json";
static NSString *const kNotify = @"dev.airdevs.dsh.live.update";

@implementation DSHAppGroupStore

+ (NSURL *)containerURL {
    return [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:kGroup];
}

+ (void)writeSnapshot:(NSDictionary *)snap {
    NSURL *dir = [self containerURL];
    if (!dir) return;
    NSURL *file = [dir URLByAppendingPathComponent:kSnapFile];
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap options:0 error:nil];
    if (!data) return;
    [data writeToURL:file atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)kNotify, NULL, NULL, YES);
}

+ (NSDictionary *)readSnapshot {
    NSURL *dir = [self containerURL];
    if (!dir) return nil;
    NSURL *file = [dir URLByAppendingPathComponent:kSnapFile];
    NSData *data = [NSData dataWithContentsOfURL:file];
    if (!data) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

@end
