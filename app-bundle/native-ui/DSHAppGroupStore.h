#import <Foundation/Foundation.h>
@interface DSHAppGroupStore : NSObject
+ (NSURL *)containerURL;
+ (void)writeSnapshot:(NSDictionary *)snap;
+ (NSDictionary *)readSnapshot;
@end
