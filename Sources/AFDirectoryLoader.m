// AFDirectoryLoader.m

#import "AFDirectoryLoader.h"
#import "AFFileEntry.h"
#include <dirent.h>
#include <sys/stat.h>
#include <sys/param.h>
#include <sys/mount.h>

// chflags hidden の印。10.5 で定義されたので、10.4 SDK には無い
#ifndef UF_HIDDEN
#define UF_HIDDEN 0x00008000
#endif

@implementation AFDirectoryListing

- (id)initWithPath:(NSString *)aPath generation:(int)gen entries:(NSArray *)list
         freeBytes:(unsigned long long)free succeeded:(BOOL)ok
{
    self = [super init];
    if (self) {
        path = [aPath copy];
        generation = gen;
        entries = [list retain];
        freeBytes = free;
        succeeded = ok;
    }
    return self;
}

- (void)dealloc
{
    [path release];
    [entries release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (int)generation { return generation; }
- (NSArray *)entries { return entries; }
- (unsigned long long)freeBytes { return freeBytes; }
- (BOOL)succeeded { return succeeded; }
- (BOOL)onNetworkVolume { return onNetworkVolume; }

@end

// スレッドに渡す依頼内容
@interface AFDirectoryLoadRequest : NSObject
{
@public
    NSString *path;
    int generation;
    id target;
    SEL selector;
}
@end

@implementation AFDirectoryLoadRequest
- (void)dealloc
{
    [path release];
    [target release];
    [super dealloc];
}
@end

@implementation AFDirectoryLoader

+ (void)loadPath:(NSString *)path generation:(int)generation
          target:(id)target selector:(SEL)selector
{
    AFDirectoryLoadRequest *request = [[AFDirectoryLoadRequest alloc] init];
    request->path = [path copy];
    request->generation = generation;
    // 読み込み中にウインドウが閉じられても落ちないよう、終わるまで保持する
    request->target = [target retain];
    request->selector = selector;
    [NSThread detachNewThreadSelector:@selector(runRequest:) toTarget:self withObject:request];
    [request release];
}

+ (void)runRequest:(AFDirectoryLoadRequest *)request
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    NSMutableArray *entries = [NSMutableArray array];
    BOOL ok = NO;
    const char *dirPath = [request->path fileSystemRepresentation];

    // 空き容量と「ネットワークボリュームか」は、フォルダ単位で1回だけ調べる
    unsigned long long freeBytes = 0;
    BOOL isNetwork = NO;
    struct statfs fs;
    if (statfs(dirPath, &fs) == 0) {
        freeBytes = (unsigned long long)fs.f_bavail * (unsigned long long)fs.f_bsize;
        isNetwork = (fs.f_flags & MNT_LOCAL) == 0;
    }

    DIR *dir = opendir(dirPath);
    if (dir != NULL) {
        ok = YES;
        struct dirent *item;
        while ((item = readdir(dir)) != NULL) {
            // 「.」で始まる隠しファイルは表示しない
            if (item->d_name[0] == '.') {
                continue;
            }
            NSString *rawName = [NSString stringWithUTF8String:item->d_name];
            if (rawName == nil) {
                continue;
            }
            NSString *fullPath = [request->path stringByAppendingPathComponent:rawName];

            struct stat st;
            if (lstat([fullPath fileSystemRepresentation], &st) != 0) {
                continue;
            }
            // Finder で非表示の印（chflags hidden）が付いたものも出さない
            if (st.st_flags & UF_HIDDEN) {
                continue;
            }
            // シンボリックリンクは、リンク先がフォルダかどうかで扱いを決める
            BOOL isSymlink = S_ISLNK(st.st_mode);
            if (isSymlink) {
                struct stat target;
                if (stat([fullPath fileSystemRepresentation], &target) == 0) {
                    st.st_mode = target.st_mode;
                }
            }
            BOOL isDir = S_ISDIR(st.st_mode);
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime];
            // HFS+ の名前は濁点が分かれた形(NFD)なので、表示用に合成した形(NFC)にする
            NSString *displayName = [rawName precomposedStringWithCanonicalMapping];

            AFFileEntry *entry = [[AFFileEntry alloc] initWithPath:fullPath name:displayName
                                                       isDirectory:isDir
                                                              size:(unsigned long long)st.st_size
                                                  modificationDate:date
                                                   onNetworkVolume:isNetwork];
            // ラベルの色はローカルだけ（NAS では1件ごとに通信が増えるので読まない）
            if (!isNetwork) {
                AFReadFinderInfoForEntry(entry, isSymlink);
            }
            [entries addObject:entry];
            [entry release];
        }
        closedir(dir);
        [entries sortUsingSelector:@selector(compareByName:)];
    }

    AFDirectoryListing *listing = [[AFDirectoryListing alloc] initWithPath:request->path
                                                                generation:request->generation
                                                                   entries:entries
                                                                 freeBytes:freeBytes
                                                                 succeeded:ok];
    listing->onNetworkVolume = isNetwork;
    [request->target performSelectorOnMainThread:request->selector withObject:listing waitUntilDone:NO];
    [listing release];

    [pool release];
}

@end
