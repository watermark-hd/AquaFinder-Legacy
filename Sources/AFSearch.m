// AFSearch.m

#import "AFSearch.h"
#import "AFFileEntry.h"
#include <dirent.h>
#include <sys/stat.h>

static const unsigned long kMaxResults = 10000;   // これ以上は探さない（画面が重くなるので）

// 中を読まないフォルダ（NAS やほかの OS が作る管理用のもの）
static BOOL AFSkipFolderName(const char *name)
{
    static const char *names[] = {
        "@eaDir", "#recycle", "#snapshot", "@Recycle", "@Recently-Snapshot", "@tmp",
        "$RECYCLE.BIN", "System Volume Information", "lost+found", "Network Trash Folder",
        "Temporary Items", NULL
    };
    int i;
    for (i = 0; names[i] != NULL; i++) {
        if (strcmp(name, names[i]) == 0) return YES;
    }
    return NO;
}

// 中を読まない種類（アプリなどのパッケージ。Finder も中は探さない）
static BOOL AFSkipPackageName(NSString *name)
{
    static NSSet *packages = nil;
    if (packages == nil) {
        packages = [[NSSet alloc] initWithObjects:@"app", @"bundle", @"framework", @"plugin", @"kext",
                    @"pkg", @"mpkg", @"rtfd", @"prefpane", @"photoslibrary", @"aplibrary",
                    @"fcpbundle", @"sparsebundle", @"xcodeproj", @"key", @"pages", @"numbers", nil];
    }
    NSString *extension = [name pathExtension];
    return [extension length] > 0 && [packages containsObject:[extension lowercaseString]];
}

// パスに「.」で始まる部分（隠しファイル）があるか
static BOOL AFPathHasHiddenComponent(NSString *path)
{
    return [path rangeOfString:@"/."].location != NSNotFound;
}

// パスから一覧の1件を作る（lstat するので裏のスレッドで）
static AFFileEntry *AFSearchEntryForPath(NSString *path, BOOL network)
{
    struct stat st;
    const char *cpath = [path fileSystemRepresentation];
    if (lstat(cpath, &st) != 0) return nil;
    BOOL isLink = S_ISLNK(st.st_mode);
    if (isLink) {
        struct stat target;
        if (stat(cpath, &target) == 0) st.st_mode = target.st_mode;
    }
    NSString *name = [[path lastPathComponent] precomposedStringWithCanonicalMapping];
    AFFileEntry *entry = [[[AFFileEntry alloc] initWithPath:path name:name isDirectory:S_ISDIR(st.st_mode)
                                                       size:(unsigned long long)st.st_size
                                           modificationDate:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime]
                                            onNetworkVolume:network] autorelease];
    if (!network) AFReadFinderInfoForEntry(entry, isLink);
    return entry;
}

// 種類の絞り込みに合うか（裏のスレッドから呼ぶ。拡張子から UTI を決めるだけで、ファイルには触らない）
static BOOL AFEntryMatchesKind(AFFileEntry *entry, int kind)
{
    if (kind == AFSearchKindAny) return YES;
    NSString *extension = [[[entry name] pathExtension] lowercaseString];
    BOOL isApp = [extension isEqualToString:@"app"];
    if ([entry isDirectory] && !isApp) {
        // パッケージ（.rtfd など）はフォルダではなく書類として扱う
        BOOL package = [extension length] > 0 && AFSkipPackageName([entry name]);
        if (kind == AFSearchKindFolder) return !package;
        if (!package) return NO;
    }
    if (kind == AFSearchKindFolder) return NO;
    if (kind == AFSearchKindApplication) return isApp;
    if (isApp) return NO;
    if (kind == AFSearchKindDocument) return YES;
    if ([extension length] == 0) return NO;

    CFStringRef conformsTo = NULL;
    switch (kind) {
        case AFSearchKindImage: conformsTo = CFSTR("public.image"); break;
        case AFSearchKindMovie: conformsTo = CFSTR("public.movie"); break;
        case AFSearchKindMusic: conformsTo = CFSTR("public.audio"); break;
        case AFSearchKindPDF:   conformsTo = CFSTR("com.adobe.pdf"); break;
        case AFSearchKindText:  conformsTo = CFSTR("public.text"); break;
        default: return YES;
    }
    CFStringRef uti = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension,
                                                            (CFStringRef)extension, NULL);
    if (uti == NULL) return NO;
    BOOL result = UTTypeConformsTo(uti, conformsTo) ? YES : NO;
    CFRelease(uti);
    return result;
}

// Spotlight の検索式の中に入れるため、特別な文字の前に \ を付ける
static NSString *AFEscapeQueryText(NSString *text)
{
    NSMutableString *escaped = [NSMutableString stringWithString:text];
    [escaped replaceOccurrencesOfString:@"\\" withString:@"\\\\" options:0 range:NSMakeRange(0, [escaped length])];
    [escaped replaceOccurrencesOfString:@"\"" withString:@"\\\"" options:0 range:NSMakeRange(0, [escaped length])];
    [escaped replaceOccurrencesOfString:@"*" withString:@"\\*" options:0 range:NSMakeRange(0, [escaped length])];
    return escaped;
}

@interface AFSearchOperation (Private)
- (void)startSpotlight;
- (void)startCrawler;
- (void)finish;
- (void)collectSpotlightResults:(BOOL)done;
- (BOOL)entryPassesFilter:(AFFileEntry *)entry;
- (void)spotlightDone;
@end

static void AFQueryNotified(CFNotificationCenterRef center, void *observer, CFStringRef name,
                            const void *object, CFDictionaryRef userInfo);

@implementation AFSearchOperation

+ (AFSearchOperation *)searchFor:(NSString *)text inFolder:(NSString *)folder
                        contents:(BOOL)contents folderIsNetwork:(BOOL)isNetwork
                          target:(id)aTarget resultsSelector:(SEL)results finishedSelector:(SEL)done
{
    return [self searchFor:text inFolder:folder contents:contents folderIsNetwork:isNetwork
                      kind:AFSearchKindAny modifiedSince:nil
                    target:aTarget resultsSelector:results finishedSelector:done];
}

+ (AFSearchOperation *)searchFor:(NSString *)text inFolder:(NSString *)folder
                        contents:(BOOL)contents folderIsNetwork:(BOOL)isNetwork
                            kind:(int)kind modifiedSince:(NSDate *)since
                          target:(id)aTarget resultsSelector:(SEL)results finishedSelector:(SEL)done
{
    AFSearchOperation *op = [[[AFSearchOperation alloc] init] autorelease];
    op->kindFilter = kind;
    op->modifiedSince = [since retain];
    op->query = [[text precomposedStringWithCanonicalMapping] copy];
    op->scopePath = [folder copy];
    op->searchContents = contents;
    op->network = isNetwork;
    op->useCrawler = (folder != nil && isNetwork);
    op->target = aTarget;
    op->resultsSelector = results;
    op->finishedSelector = done;
    op->pending = [[NSMutableArray alloc] init];
    op->pendingLock = [[NSLock alloc] init];
    // 見つけたものは 0.25 秒ごとにまとめて画面へ（ドラッグ中なども動くよう、いろいろなモードで）
    op->flushTimer = [[NSTimer timerWithTimeInterval:0.25 target:op selector:@selector(flush:)
                                            userInfo:nil repeats:YES] retain];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    [loop addTimer:op->flushTimer forMode:NSDefaultRunLoopMode];
    [loop addTimer:op->flushTimer forMode:NSEventTrackingRunLoopMode];
    [loop addTimer:op->flushTimer forMode:NSModalPanelRunLoopMode];
    if (op->useCrawler) {
        [op startCrawler];
    } else {
        [op startSpotlight];
    }
    return op;
}

- (void)dealloc
{
    [query release];
    [scopePath release];
    [modifiedSince release];
    [skipPaths release];
    [queue release];
    [queueLock release];
    [pending release];
    [pendingLock release];
    [flushTimer release];
    [super dealloc];
}

- (BOOL)isFinished { return finished; }
- (BOOL)isLimited { return limited; }
- (BOOL)usesCrawler { return useCrawler; }

- (void)stopSpotlight
{
    if (mdQuery == NULL) return;
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetLocalCenter(), self, NULL, mdQuery);
    MDQueryStop(mdQuery);
    CFRelease(mdQuery);
    mdQuery = NULL;
}

- (void)cancel
{
    cancelled = YES;
    target = nil;
    [self stopSpotlight];
    [flushTimer invalidate];
    finished = YES;
}

// ---------------------------------------------------------------------------
// 画面へ渡す（メインスレッド）

// 種類と変更日の絞り込み（裏のスレッドから）
- (BOOL)entryPassesFilter:(AFFileEntry *)entry
{
    if (modifiedSince != nil && [[entry modificationDate] compare:modifiedSince] == NSOrderedAscending) return NO;
    return AFEntryMatchesKind(entry, kindFilter);
}

- (void)addResults:(NSArray *)found
{
    [pendingLock lock];
    [pending addObjectsFromArray:found];
    [pendingLock unlock];
}

- (void)flush:(NSTimer *)timer
{
    [pendingLock lock];
    NSArray *batch = [[pending copy] autorelease];
    [pending removeAllObjects];
    [pendingLock unlock];
    if (!cancelled && [batch count] > 0) {
        [target performSelector:resultsSelector withObject:batch];
    }
}

- (void)finish
{
    if (finished) return;
    [self flush:nil];
    finished = YES;
    [flushTimer invalidate];
    if (!cancelled) [target performSelector:finishedSelector];
}

// ---------------------------------------------------------------------------
// Spotlight

- (void)startSpotlight
{
    NSString *text = AFEscapeQueryText(query);
    NSString *expression;
    if (searchContents) {
        expression = [NSString stringWithFormat:@"(kMDItemFSName == \"*%@*\"cd) || (kMDItemTextContent == \"%@*\"cdw)",
                      text, text];
    } else {
        expression = [NSString stringWithFormat:@"kMDItemFSName == \"*%@*\"cd", text];
    }
    mdQuery = MDQueryCreate(kCFAllocatorDefault, (CFStringRef)expression, NULL, NULL);
    if (mdQuery == NULL) {
        [self finish];
        return;
    }
    NSArray *scopes = scopePath != nil ? [NSArray arrayWithObject:scopePath]
                                       : [NSArray arrayWithObject:(NSString *)kMDQueryScopeComputer];
    MDQuerySetSearchScope(mdQuery, (CFArrayRef)scopes, 0);
    CFNotificationCenterRef center = CFNotificationCenterGetLocalCenter();
    CFNotificationCenterAddObserver(center, self, AFQueryNotified, kMDQueryProgressNotification, mdQuery,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, self, AFQueryNotified, kMDQueryDidFinishNotification, mdQuery,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    if (!MDQueryExecute(mdQuery, 0)) {   // 集め終わったら止まる（その後の変化は追わない）
        [self stopSpotlight];
        [self finish];
    }
}

static void AFQueryNotified(CFNotificationCenterRef center, void *observer, CFStringRef name,
                            const void *object, CFDictionaryRef userInfo)
{
    AFSearchOperation *op = (AFSearchOperation *)observer;
    [op collectSpotlightResults:CFEqual(name, kMDQueryDidFinishNotification)];
}

- (void)collectSpotlightResults:(BOOL)done
{
    if (mdQuery == NULL || cancelled) return;
    MDQueryDisableUpdates(mdQuery);
    CFIndex count = MDQueryGetResultCount(mdQuery);
    NSMutableArray *paths = [NSMutableArray array];
    CFIndex i;
    for (i = delivered; i < count && resultCount < kMaxResults; i++) {
        MDItemRef item = (MDItemRef)MDQueryGetResultAtIndex(mdQuery, i);
        NSString *path = [(NSString *)MDItemCopyAttribute(item, kMDItemPath) autorelease];
        if (path == nil || AFPathHasHiddenComponent(path)) continue;
        [paths addObject:path];
        resultCount++;
    }
    delivered = count;
    MDQueryEnableUpdates(mdQuery);
    if (resultCount >= kMaxResults) {
        limited = YES;
        done = YES;
    }

    if ([paths count] > 0) {
        // サイズや日付を読むのは裏で
        pendingBuilders++;
        [self retain];   // スレッドが終わるまで
        [NSThread detachNewThreadSelector:@selector(buildEntries:) toTarget:self withObject:paths];
    }
    if (done) {
        [self stopSpotlight];
        if (pendingBuilders == 0) [self spotlightDone];
    }
}

- (void)buildEntries:(NSArray *)paths
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableArray *found = [NSMutableArray array];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil && !cancelled) {
        AFFileEntry *entry = AFSearchEntryForPath(path, NO);
        if (entry != nil && [self entryPassesFilter:entry]) [found addObject:entry];
        if ([found count] >= 200) {
            [self addResults:found];
            [found removeAllObjects];
        }
    }
    [self addResults:found];
    [self performSelectorOnMainThread:@selector(builderFinished) withObject:nil waitUntilDone:NO];
    [pool release];
}

- (void)builderFinished
{
    pendingBuilders--;
    if (pendingBuilders == 0 && mdQuery == NULL) [self spotlightDone];
    [self release];   // buildEntries: のスレッド用
}

- (void)spotlightDone
{
    if (finished || cancelled) return;
    // Spotlight の索引がない（外付けのディスク、索引をオフにした古い Mac など）と何も見つからないので、
    // 0 件なら自前でたどり直す。内容での検索はできないので、名前で探す
    if (resultCount == 0 && !useCrawler) {
        useCrawler = YES;
        [self startCrawler];
        return;
    }
    [self finish];
}

// ---------------------------------------------------------------------------
// 自前でたどる（NAS など）

- (void)startCrawler
{
    if (scopePath != nil) {
        queue = [[NSMutableArray alloc] initWithObjects:scopePath, nil];
    } else {
        // 「このMac」: 起動ディスクの、人が作ったファイルがある所だけ（Finder の検索もシステムのファイルは出さない）。
        // 自分のホームを先に探す（見つけてほしいものはたいていここにある）
        NSString *home = NSHomeDirectory();
        queue = [[NSMutableArray alloc] initWithObjects:home, @"/", nil];
        skipPaths = [[NSSet alloc] initWithObjects:home,
            [home stringByAppendingPathComponent:@"Library"],
            @"/System", @"/Library", @"/Volumes", @"/private", @"/dev", @"/net", @"/home", @"/Network",
            @"/cores", @"/bin", @"/sbin", @"/usr", @"/opt", @"/etc", @"/tmp", @"/var", @"/automount", nil];
    }
    queueLock = [[NSConditionLock alloc] initWithCondition:1];
    // NAS は返事待ちが長いので多めに、ローカルはディスクが1つなので少なめに
    int count = network ? 6 : 2;
    runningThreads = count;
    int i;
    for (i = 0; i < count; i++) {
        [self retain];   // スレッドが終わるまで
        [NSThread detachNewThreadSelector:@selector(crawlWorker:) toTarget:self withObject:nil];
    }
}

// 1つのフォルダを読む。名前が合ったものは結果に、中を読むフォルダは返す
- (NSArray *)scanFolder:(NSString *)folder
{
    NSMutableArray *subfolders = [NSMutableArray array];
    NSMutableArray *found = [NSMutableArray array];
    DIR *dir = opendir([folder fileSystemRepresentation]);
    if (dir == NULL) return subfolders;
    struct dirent *item;
    while ((item = readdir(dir)) != NULL && !cancelled && !limited) {
        const char *cname = item->d_name;
        if (cname[0] == '.') continue;
        BOOL isDir = (item->d_type == DT_DIR);
        BOOL isLink = (item->d_type == DT_LNK);
        NSString *name = [NSString stringWithUTF8String:cname];
        if (name == nil) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (item->d_type == DT_UNKNOWN) {
            // 種類を教えてくれないファイルシステムのときだけ、1件ずつ調べる
            struct stat st;
            if (lstat([path fileSystemRepresentation], &st) != 0) continue;
            isDir = S_ISDIR(st.st_mode);
            isLink = S_ISLNK(st.st_mode);
        }
        // 大文字・小文字や、濁点の付け方（NFC/NFD）の違いは区別しない
        if ([name rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) {
            AFFileEntry *entry = AFSearchEntryForPath(path, network);
            if (entry != nil && [self entryPassesFilter:entry]) [found addObject:entry];
        }
        if (isDir && !isLink && !AFSkipFolderName(cname) && !AFSkipPackageName(name)
            && ![skipPaths containsObject:path]) {
            [subfolders addObject:path];
        }
    }
    closedir(dir);
    if ([found count] > 0) {
        [pendingLock lock];
        resultCount += [found count];
        if (resultCount >= kMaxResults) {
            limited = YES;     // これ以上は探さない（見つかった分は出す）
        }
        [pending addObjectsFromArray:found];
        [pendingLock unlock];
    }
    return subfolders;
}

- (void)crawlWorker:(id)unused
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    while (!cancelled && !limited) {
        NSAutoreleasePool *inner = [[NSAutoreleasePool alloc] init];
        if (![queueLock lockWhenCondition:1 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.2]]) {
            // 今は読むフォルダがない: ほかのスレッドも何もしていなければ終わり
            [queueLock lock];
            BOOL done = ([queue count] == 0 && activeWorkers == 0);
            [queueLock unlockWithCondition:([queue count] > 0 ? 1 : 0)];
            [inner release];
            if (done) break;
            continue;
        }
        NSString *folder = [[[queue objectAtIndex:0] retain] autorelease];
        [queue removeObjectAtIndex:0];   // 先に入れたもの（浅いフォルダ）から
        activeWorkers++;
        [queueLock unlockWithCondition:([queue count] > 0 ? 1 : 0)];

        NSArray *subfolders = [self scanFolder:folder];

        [queueLock lock];
        [queue addObjectsFromArray:subfolders];
        activeWorkers--;
        [queueLock unlockWithCondition:([queue count] > 0 ? 1 : 0)];
        [inner release];
    }
    [pendingLock lock];
    runningThreads--;
    BOOL last = (runningThreads == 0);
    [pendingLock unlock];
    if (last) {
        [self performSelectorOnMainThread:@selector(crawlerFinished) withObject:nil waitUntilDone:NO];
    }
    [pool release];
    [self release];   // startCrawler でスレッド用に retain した分
}

- (void)crawlerFinished
{
    [self finish];
}

@end
