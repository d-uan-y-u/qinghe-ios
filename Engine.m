#import "Engine.h"
#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>
extern int node_start(int argc, char **argv);

void QHStart(NSString *script, NSString *directory, NSString *statusFile) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSThread *thread = [[NSThread alloc] initWithBlock:^{
            @autoreleasepool {
                // Run V8 in interpreter mode on iOS, where app signing does not grant JIT.
                NSArray<NSString *> *arguments = @[@"node", @"--jitless", @"--no-experimental-fetch", script, directory, statusFile];
                size_t length = 0;
                for (NSString *arg in arguments) length += strlen(arg.UTF8String) + 1;
                char *buffer = calloc(length, 1);
                if (!buffer) {
                    [@"{\"error\":\"engine-memory\"}" writeToFile:statusFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                    return;
                }
                char *argv[7] = {0};
                char *cursor = buffer;
                for (NSUInteger i = 0; i < arguments.count; i++) {
                    const char *arg = arguments[i].UTF8String;
                    size_t count = strlen(arg) + 1;
                    memcpy(cursor, arg, count);
                    argv[i] = cursor;
                    cursor += count;
                }
                int code = node_start((int)arguments.count, argv);
                free(buffer);
                if (![[NSFileManager defaultManager] fileExistsAtPath:statusFile]) {
                    NSString *failure = [NSString stringWithFormat:@"{\"error\":\"engine-exit\",\"exitCode\":%d}", code];
                    [failure writeToFile:statusFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                }
            }
        }];
        thread.stackSize = 8 * 1024 * 1024;
        thread.name = @"Qinghe.Cat";
        [thread start];
    });
}
