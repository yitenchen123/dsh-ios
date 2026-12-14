/*
 * DSHTransport (implementation) — 见 .h 说明。
 */
#import "DSHTransport.h"
#import <spawn.h>
#import <unistd.h>
#import <dispatch/dispatch.h>

extern char **environ;

static NSString *const kPortFile  = @"/var/jb/var/log/dsh-app/web-port";
static NSString *const kTokenFile = @"/var/jb/var/log/dsh-app/web-token";
static NSString *const kDefaultPort  = @"3080";
static NSString *const kDefaultToken = @"dshios-fixed-token-8f3a2c";
static NSString *const kHelperPath   = @"/var/jb/usr/bin/dsh-app-helper";

@implementation DSHTransport

+ (instancetype)shared {
    static DSHTransport *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[self alloc] init]; });
    return s;
}

- (NSString *)readFile:(NSString *)path fallback:(NSString *)fb {
    NSString *str = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    str = [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return str.length > 0 ? str : fb;
}

- (NSString *)port  { return [self readFile:kPortFile  fallback:kDefaultPort]; }
- (NSString *)token { return [self readFile:kTokenFile fallback:kDefaultToken]; }

- (NSURL *)baseURL {
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@", self.port]];
}

- (NSURL *)rootURLWithToken {
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/?token=%@",
                                 self.port, self.token]];
}

- (void)ensureDaemonInBackground {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (access([kHelperPath UTF8String], X_OK) != 0) return;
        pid_t pid = -1;
        char *const argv[] = { (char *)[kHelperPath UTF8String], NULL };
        posix_spawn(&pid, [kHelperPath UTF8String], NULL, NULL, argv, environ);
    });
}

@end
