/*
 * DSHTransport (implementation) — 见 .h 说明。
 */
#import "DSHTransport.h"
#import <spawn.h>
#import <unistd.h>
#import <dispatch/dispatch.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <string.h>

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

- (NSInteger)probeStatus {
    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return -1;

    struct timeval tv;
    tv.tv_sec = 0; tv.tv_usec = 200000;
    setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    tv.tv_sec = 1; tv.tv_usec = 0;
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    int portNum = [self port].intValue;
    if (portNum <= 0 || portNum > 65535) portNum = kDefaultPort.intValue;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)portNum);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    NSInteger status = -1;
    if (connect(sock, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
        NSString *req = [NSString stringWithFormat:
            @"GET /?token=%@ HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nConnection: close\r\n\r\n",
            self.token, portNum];
        const char *bytes = req.UTF8String;
        size_t total = strlen(bytes), sent = 0;
        while (sent < total) {
            ssize_t n = send(sock, bytes + sent, total - sent, 0);
            if (n <= 0) break;
            sent += (size_t)n;
        }
        if (sent == total) {
            char buf[256];
            ssize_t n = recv(sock, buf, sizeof(buf) - 1, 0);
            if (n > 0) {
                buf[n] = '\0';
                int code = 0;
                if (sscanf(buf, "HTTP/%*d.%*d %d", &code) == 1) status = code;
            }
        }
    }
    close(sock);
    return status;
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
