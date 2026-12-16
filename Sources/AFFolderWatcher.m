// AFFolderWatcher.m

#import "AFFolderWatcher.h"
#import "AFInfoPanelController.h"   // AFFolderContentsChangedNotification
#include <sys/types.h>
#include <sys/event.h>
#include <sys/time.h>
#include <fcntl.h>
#include <unistd.h>

// 変化が続けて起きたとき（コピー中など）に、知らせをまとめる時間
static const NSTimeInterval kCoalesceDelay = 0.25;

@interface AFFolderWatcher (Private)
- (void)watchLoop:(id)unused;
- (void)folderChanged:(NSString *)path;
- (void)postChange:(NSString *)path;
@end

@implementation AFFolderWatcher

+ (AFFolderWatcher *)sharedWatcher
{
    static AFFolderWatcher *shared = nil;
    if (shared == nil) shared = [[AFFolderWatcher alloc] init];
    return shared;
}

- (id)init
{
    self = [super init];
    if (self) {
        kq = kqueue();
        watches = [[NSMutableDictionary alloc] init];
        pendingPaths = [[NSMutableSet alloc] init];
        lock = [[NSLock alloc] init];
        if (kq >= 0) {
            [NSThread detachNewThreadSelector:@selector(watchLoop:) toTarget:self withObject:nil];
        }
    }
    return self;
}

- (void)watchPath:(NSString *)path
{
    if (path == nil || kq < 0) return;
    [lock lock];
    NSMutableArray *watch = [watches objectForKey:path];
    if (watch != nil) {
        int count = [[watch objectAtIndex:1] intValue];
        [watch replaceObjectAtIndex:1 withObject:[NSNumber numberWithInt:count + 1]];
        [lock unlock];
        return;
    }
    // O_EVTONLY: 監視のためだけに開く（ディスクの取り出しを邪魔しない）
    int fd = open([path fileSystemRepresentation], O_EVTONLY);
    if (fd < 0) {
        [lock unlock];
        return;
    }
    [watches setObject:[NSMutableArray arrayWithObjects:[NSNumber numberWithInt:fd], [NSNumber numberWithInt:1], nil]
                forKey:path];
    [lock unlock];

    struct kevent change;
    EV_SET(&change, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
           NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME, 0, NULL);
    kevent(kq, &change, 1, NULL, 0, NULL);
}

- (void)unwatchPath:(NSString *)path
{
    if (path == nil) return;
    [lock lock];
    NSMutableArray *watch = [watches objectForKey:path];
    if (watch != nil) {
        int count = [[watch objectAtIndex:1] intValue] - 1;
        if (count > 0) {
            [watch replaceObjectAtIndex:1 withObject:[NSNumber numberWithInt:count]];
        } else {
            close([[watch objectAtIndex:0] intValue]);   // 閉じると kqueue からも外れる
            [watches removeObjectForKey:path];
        }
    }
    [lock unlock];
}

// 監視係のスレッド。変化が起きたら、どのフォルダかを調べてメインスレッドへ
- (void)watchLoop:(id)unused
{
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        struct kevent events[8];
        int n = kevent(kq, NULL, 0, events, 8, NULL);
        int i;
        for (i = 0; i < n; i++) {
            int fd = (int)events[i].ident;
            NSString *changed = nil;
            [lock lock];
            NSEnumerator *e = [watches keyEnumerator];
            NSString *path;
            while ((path = [e nextObject]) != nil) {
                if ([[[watches objectForKey:path] objectAtIndex:0] intValue] == fd) {
                    changed = [[path copy] autorelease];
                    break;
                }
            }
            [lock unlock];
            if (changed != nil) {
                [self performSelectorOnMainThread:@selector(folderChanged:) withObject:changed waitUntilDone:NO];
            }
        }
        [pool release];
    }
}

- (void)folderChanged:(NSString *)path
{
    if ([pendingPaths containsObject:path]) return;   // もう知らせる予定
    [pendingPaths addObject:path];
    [self performSelector:@selector(postChange:) withObject:path afterDelay:kCoalesceDelay];
}

- (void)postChange:(NSString *)path
{
    [pendingPaths removeObject:path];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFFolderContentsChangedNotification object:path];
}

@end
