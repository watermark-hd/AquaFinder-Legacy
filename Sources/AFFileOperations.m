// AFFileOperations.m

#import "AFFileOperations.h"
#import "AFProgressWindow.h"
#import "AFFormatters.h"
#import "AFInfoPanelController.h"   // AFFolderContentsChangedNotification
#import <CoreServices/CoreServices.h>
#include <sys/stat.h>
#include <sys/param.h>
#include <sys/mount.h>
#include <errno.h>
#include <string.h>

// ---------------------------------------------------------------------------
// コピーの1回分（複数のファイルを1つずつ順番にコピーする）

@interface AFCopyJob : NSObject
{
@public
    NSMutableArray *sources;    // まだコピーしていないパス
    NSString *folder;
    BOOL duplicate;
    BOOL move;                  // YES なら移動（ドラッグ＆ドロップ）
    id target;
    SEL selector;
    NSMutableArray *createdPaths;
    NSMutableArray *createdSources;     // createdPaths のそれぞれの元（取り消し用）
    NSMutableArray *failedPaths;
    NSMutableSet *sourceFolders;  // 移動で中身が減ったフォルダ
    NSString *currentSource;
    NSString *currentDestination;
    FSFileOperationRef operation;

    // 進み具合のウインドウ
    AFProgressRow *row;         // コピーに時間がかかるときだけ作る
    BOOL started;
    BOOL cancelled;             // 停止ボタンが押された
    NSUInteger itemCount;       // 全部で何項目か
    NSUInteger itemIndex;       // 今いくつ目か（1から）
    NSDate *itemStartDate;      // 今の項目のコピーを始めた時刻（残り時間の計算用）
}
- (void)startNext;
- (void)currentFinishedWithError:(OSStatus)error;
- (void)updateProgress:(NSDictionary *)status;
- (void)showProgressRowForName:(NSString *)name;
- (void)stop:(id)sender;
@end

// FSPathCopyObjectAsync の進み具合の知らせ（メインスレッドの RunLoop で呼ばれる）
static void AFCopyStatusCallback(FSFileOperationRef fileOp, const char *currentItem,
                                 FSFileOperationStage stage, OSStatus error,
                                 CFDictionaryRef statusDictionary, void *info)
{
    AFCopyJob *job = (AFCopyJob *)info;
    if (stage == kFSOperationStageComplete) {
        [job currentFinishedWithError:error];
    } else if (statusDictionary != NULL) {
        [job updateProgress:(NSDictionary *)statusDictionary];
    }
}

@implementation AFCopyJob

- (id)init
{
    self = [super init];
    if (self) {
        createdPaths = [[NSMutableArray alloc] init];
        failedPaths = [[NSMutableArray alloc] init];
        createdSources = [[NSMutableArray alloc] init];
        sourceFolders = [[NSMutableSet alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [sources release];
    [folder release];
    [target release];
    [createdPaths release];
    [failedPaths release];
    [createdSources release];
    [sourceFolders release];
    [currentSource release];
    [currentDestination release];
    [itemStartDate release];
    [super dealloc];
}

- (NSString *)destinationNameFor:(NSString *)source
{
    NSString *name = [source lastPathComponent];
    if (move) {
        return [AFFileOperations uniqueNameForName:name inFolder:folder];
    }
    BOOL sameFolder = [[[source stringByDeletingLastPathComponent] stringByStandardizingPath]
                          isEqualToString:[folder stringByStandardizingPath]];
    if (duplicate || sameFolder) {
        // 「名前 のコピー.拡張子」（同じフォルダに貼り付けたときも同じ）
        NSString *extension = [name pathExtension];
        NSString *base = [extension length] > 0 ? [name stringByDeletingPathExtension] : name;
        NSString *copyName = [NSString stringWithFormat:AFLocalized(@"%@ copy"), base];
        if ([extension length] > 0) {
            copyName = [copyName stringByAppendingPathExtension:extension];
        }
        name = copyName;
    }
    return [AFFileOperations uniqueNameForName:name inFolder:folder];
}

- (void)startNext
{
    if (!started) {
        started = YES;
        itemCount = [sources count];
    }
    if ([sources count] == 0 || cancelled) {
        [[AFProgressWindow sharedWindow] removeRow:row];
        row = nil;
        NSDictionary *result = [NSDictionary dictionaryWithObjectsAndKeys:
            createdPaths, @"paths", createdSources, @"sources", failedPaths, @"errors", folder, @"folder",
            sourceFolders, @"sourceFolders", [NSNumber numberWithBool:move], @"move", nil];
        [target performSelector:selector withObject:result];
        [self release];   // copyPaths: で retain した分
        return;
    }

    [currentSource release];
    currentSource = [[sources objectAtIndex:0] copy];
    [sources removeObjectAtIndex:0];
    itemIndex++;

    // フォルダを自分自身の中にコピーしようとしたら飛ばす
    NSString *standardSource = [currentSource stringByStandardizingPath];
    NSString *standardFolder = [folder stringByStandardizingPath];
    if ([standardFolder isEqualToString:standardSource] ||
        [standardFolder hasPrefix:[standardSource stringByAppendingString:@"/"]]) {
        [failedPaths addObject:currentSource];
        [self startNext];
        return;
    }

    // 移動で、もともとそのフォルダにあるものは何もしない
    if (move && [[standardSource stringByDeletingLastPathComponent] isEqualToString:standardFolder]) {
        [self startNext];
        return;
    }

    NSString *destName = [self destinationNameFor:currentSource];
    [currentDestination release];
    currentDestination = [[folder stringByAppendingPathComponent:destName] copy];

    if (move) {
        [sourceFolders addObject:[currentSource stringByDeletingLastPathComponent]];
        // 同じボリュームの中なら rename() で一瞬で終わる
        if (rename([currentSource fileSystemRepresentation], [currentDestination fileSystemRepresentation]) == 0) {
            [self currentFinishedWithError:noErr];
            return;
        }
        if (errno != EXDEV) {
            [self currentFinishedWithError:(OSStatus)errno];
            return;
        }
        // 別のボリュームへの移動（⌘ドラッグ）: OS にコピーしてから元を消してもらう
    }

    [self showProgressRowForName:destName];

    // CFRunLoopGetMain は 10.5 から。ここは必ずメインスレッドなので Current で同じこと
    operation = FSFileOperationCreate(kCFAllocatorDefault);
    OSStatus status = FSFileOperationScheduleWithRunLoop(operation, CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
    if (status == noErr) {
        FSFileOperationClientContext context;
        memset(&context, 0, sizeof(context));
        context.info = self;
        if (move) {
            status = FSPathMoveObjectAsync(operation, [currentSource fileSystemRepresentation],
                                           [folder fileSystemRepresentation], (CFStringRef)destName,
                                           kFSFileOperationDefaultOptions, AFCopyStatusCallback, 0.3, &context);
        } else {
            status = FSPathCopyObjectAsync(operation, [currentSource fileSystemRepresentation],
                                           [folder fileSystemRepresentation], (CFStringRef)destName,
                                           kFSFileOperationDefaultOptions, AFCopyStatusCallback, 0.3, &context);
        }
    }
    if (status != noErr) {
        [self currentFinishedWithError:status];
    }
}

- (void)currentFinishedWithError:(OSStatus)error
{
    if (error == noErr) {
        [createdPaths addObject:currentDestination];
        [createdSources addObject:currentSource];
    } else if (error == userCanceledErr) {
        // 停止ボタン: 途中までコピーしたもの（このコピーで作ったもの）は消す
        if (currentDestination != nil
            && [[NSFileManager defaultManager] fileExistsAtPath:currentDestination]
            && [[NSFileManager defaultManager] fileExistsAtPath:currentSource]) {
            [[NSFileManager defaultManager] removeFileAtPath:currentDestination handler:nil];
        }
    } else {
        [failedPaths addObject:currentSource];
    }
    if (operation != NULL) {
        FSFileOperationUnscheduleFromRunLoop(operation, CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
        CFRelease(operation);
        operation = NULL;
    }
    // コールバックの中から次を始めないよう、いったん RunLoop に戻ってから
    [self performSelector:@selector(startNext) withObject:nil afterDelay:0];
}

// ---------------------------------------------------------------------------
// 進み具合のウインドウ

- (void)showProgressRowForName:(NSString *)name
{
    if (row == nil) {
        row = [[AFProgressWindow sharedWindow] addRowWithTarget:self stopAction:@selector(stop:)];
        [row setFraction:-1];
        [row setDetail:AFLocalized(@"Preparing...")];
    }
    NSString *folderName = [folder lastPathComponent];
    if ([folder isEqualToString:NSHomeDirectory()] || [folder isEqualToString:@"/"]) {
        folderName = [[NSFileManager defaultManager] displayNameAtPath:folder];
    }
    NSString *format;
    NSString *title;
    if (itemCount > 1) {
        format = move ? AFLocalized(@"Moving %d items to \"%@\"") : AFLocalized(@"Copying %d items to \"%@\"");
        title = [NSString stringWithFormat:format, (int)itemCount, folderName];
    } else {
        format = move ? AFLocalized(@"Moving \"%@\" to \"%@\"") : AFLocalized(@"Copying \"%@\" to \"%@\"");
        title = [NSString stringWithFormat:format, name, folderName];
    }
    [row setTitle:title];
    // アイコンは種類から（ファイルに触らない。NAS でも速い）
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    BOOL isDirectory = NO;
    [[NSFileManager defaultManager] fileExistsAtPath:currentSource isDirectory:&isDirectory];
    NSString *extension = [currentSource pathExtension];
    NSImage *icon = (isDirectory && [extension length] == 0)
        ? [ws iconForFileType:NSFileTypeForHFSTypeCode('fldr')] : [ws iconForFileType:extension];
    [row setIcon:icon];

    [itemStartDate release];
    itemStartDate = [[NSDate date] retain];
}

- (void)updateProgress:(NSDictionary *)status
{
    if (row == nil || cancelled) return;
    unsigned long long done = [[status objectForKey:(NSString *)kFSOperationBytesCompleteKey] unsignedLongLongValue];
    unsigned long long total = [[status objectForKey:(NSString *)kFSOperationTotalBytesKey] unsignedLongLongValue];
    if (total == 0) {
        [row setFraction:-1];
        return;
    }
    double itemFraction = (double)done / (double)total;
    // 複数の項目: 終わった項目の数 + 今の項目の割合
    double fraction = itemCount > 1 ? ((double)(itemIndex - 1) + itemFraction) / (double)itemCount : itemFraction;
    [row setFraction:fraction];

    NSString *detail = [NSString stringWithFormat:AFLocalized(@"%@ of %@"),
                        AFFormatByteCount(done), AFFormatByteCount(total)];
    if (itemCount > 1) {
        detail = [NSString stringWithFormat:AFLocalized(@"Item %d of %d - %@"), (int)itemIndex, (int)itemCount, detail];
    }
    // 残り時間（今の項目の分。最初の1秒は速さが安定しないので出さない）
    NSTimeInterval elapsed = -[itemStartDate timeIntervalSinceNow];
    if (elapsed > 1.0 && done > 0 && done < total) {
        double remaining = elapsed * (double)(total - done) / (double)done;
        NSString *timeText;
        if (remaining < 5) {
            timeText = AFLocalized(@"Less than 5 seconds");
        } else if (remaining < 60) {
            timeText = [NSString stringWithFormat:AFLocalized(@"About %d seconds"), ((int)remaining + 4) / 5 * 5];
        } else {
            timeText = [NSString stringWithFormat:AFLocalized(@"About %d minutes"), (int)(remaining / 60.0 + 0.5)];
        }
        detail = [NSString stringWithFormat:@"%@ - %@", detail, timeText];
    }
    [row setDetail:detail];
}

// 停止ボタン
- (void)stop:(id)sender
{
    if (cancelled) return;
    cancelled = YES;
    [sources removeAllObjects];
    if (operation != NULL) {
        // Tiger では取り消しても「終わった」知らせが来ないことがあるので、待たずに自分で片付ける
        // （currentFinishedWithError: で RunLoop から外すので、あとから知らせが来ることもない）
        FSFileOperationCancel(operation);
        [self currentFinishedWithError:userCanceledErr];
    }
}

@end

// ---------------------------------------------------------------------------

// パスの文字列だけで、どのボリュームにあるかを決める（ディスクには触らない）。
// /Volumes/名前/... ならそのボリューム、それ以外は起動ディスク。
static NSString *AFVolumeRootForPath(NSString *path)
{
    NSArray *parts = [[path stringByStandardizingPath] pathComponents];
    if ([parts count] >= 3 && [[parts objectAtIndex:1] isEqualToString:@"Volumes"]) {
        return [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]];
    }
    return @"/";
}

@implementation AFFileOperations

+ (NSString *)uniqueNameForName:(NSString *)name inFolder:(NSString *)folder
{
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:[folder stringByAppendingPathComponent:name]]) {
        return name;
    }
    NSString *extension = [name pathExtension];
    NSString *base = [extension length] > 0 ? [name stringByDeletingPathExtension] : name;
    int counter;
    for (counter = 2; counter < 10000; counter++) {
        NSString *candidate = [NSString stringWithFormat:@"%@ %d", base, counter];
        if ([extension length] > 0) {
            candidate = [candidate stringByAppendingPathExtension:extension];
        }
        if (![fm fileExistsAtPath:[folder stringByAppendingPathComponent:candidate]]) {
            return candidate;
        }
    }
    return name;
}

+ (NSString *)createNewFolderIn:(NSString *)folder errorMessage:(NSString **)errorMessage
{
    NSString *name = [self uniqueNameForName:AFLocalized(@"untitled folder") inFolder:folder];
    NSString *path = [folder stringByAppendingPathComponent:name];
    if (mkdir([path fileSystemRepresentation], 0755) != 0) {
        if (errorMessage) *errorMessage = [NSString stringWithUTF8String:strerror(errno)];
        return nil;
    }
    return path;
}

+ (NSString *)renamePath:(NSString *)path toName:(NSString *)newName errorMessage:(NSString **)errorMessage
{
    newName = [newName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([newName length] == 0 || [newName rangeOfString:@"/"].location != NSNotFound
        || [newName hasPrefix:@"."]) {
        if (errorMessage) *errorMessage = AFLocalized(@"That name can't be used.");
        return nil;
    }
    NSString *newPath = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:newName];
    if ([newPath isEqualToString:path]) {
        return path;
    }
    // 大文字小文字だけの変更（abc → ABC）は、同じファイルとして存在して見えるので許可する
    BOOL caseOnly = [[newPath lowercaseString] isEqualToString:[path lowercaseString]];
    if (!caseOnly && [[NSFileManager defaultManager] fileExistsAtPath:newPath]) {
        if (errorMessage) *errorMessage = [NSString stringWithFormat:
            AFLocalized(@"The name \"%@\" is already taken."), newName];
        return nil;
    }
    if (rename([path fileSystemRepresentation], [newPath fileSystemRepresentation]) != 0) {
        if (errorMessage) *errorMessage = [NSString stringWithUTF8String:strerror(errno)];
        return nil;
    }
    return newPath;
}

// そのパスがあるボリュームのゴミ箱（起動ディスクなら ~/.Trash）。無ければ nil
static NSString *AFTrashFolderForPath(NSString *path)
{
    FSRef ref;
    if (FSPathMakeRef((const UInt8 *)[path fileSystemRepresentation], &ref, NULL) != noErr) return nil;
    FSCatalogInfo info;
    if (FSGetCatalogInfo(&ref, kFSCatInfoVolume, &info, NULL, NULL, NULL) != noErr) return nil;
    FSRef trashRef;
    if (FSFindFolder(info.volume, kTrashFolderType, kCreateFolder, &trashRef) != noErr) return nil;
    UInt8 buffer[PATH_MAX];
    if (FSRefMakePath(&trashRef, buffer, sizeof(buffer)) != noErr) return nil;
    return [NSString stringWithUTF8String:(const char *)buffer];
}

+ (NSArray *)trashPaths:(NSArray *)paths failed:(NSMutableArray *)failed
{
    // 自分でゴミ箱へ rename() する（NSWorkspace に頼むと、どこに入ったか分からず取り消せない）
    NSMutableArray *pairs = [NSMutableArray array];
    NSMutableSet *trashFolders = [NSMutableSet set];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        NSString *trash = AFTrashFolderForPath(path);
        if (trash == nil || [[path stringByDeletingLastPathComponent] isEqualToString:trash]) {
            [failed addObject:path];
            continue;
        }
        NSString *name = [self uniqueNameForName:[path lastPathComponent] inFolder:trash];
        NSString *destination = [trash stringByAppendingPathComponent:name];
        if (rename([path fileSystemRepresentation], [destination fileSystemRepresentation]) != 0) {
            [failed addObject:path];
            continue;
        }
        [pairs addObject:[NSArray arrayWithObjects:path, destination, nil]];
        [trashFolders addObject:trash];
    }
    // Dock のゴミ箱の絵（空・いっぱい）を更新してもらう
    e = [trashFolders objectEnumerator];
    while ((path = [e nextObject]) != nil) {
        [[NSWorkspace sharedWorkspace] noteFileSystemChanged:path];
    }
    return pairs;
}

+ (BOOL)moveToTrash:(NSArray *)paths
{
    return [self moveToTrash:paths trashedPairs:NULL];
}

+ (BOOL)moveToTrash:(NSArray *)paths trashedPairs:(NSArray **)trashedPairs
{
    if ([paths count] == 0) return NO;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];

    NSMutableArray *remaining = [NSMutableArray array];
    NSArray *pairs = [self trashPaths:paths failed:remaining];
    if (trashedPairs != NULL) *trashedPairs = pairs;
    if ([remaining count] == 0) {
        return YES;
    }

    // 自分で入れられなかったもの: NSWorkspace にも頼んでみる（フォルダごとにまとめて渡す）
    NSMutableDictionary *byFolder = [NSMutableDictionary dictionary];
    NSEnumerator *e = [remaining objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        NSString *folder = [path stringByDeletingLastPathComponent];
        NSMutableArray *names = [byFolder objectForKey:folder];
        if (names == nil) {
            names = [NSMutableArray array];
            [byFolder setObject:names forKey:folder];
        }
        [names addObject:[path lastPathComponent]];
    }

    NSMutableDictionary *failed = [NSMutableDictionary dictionary];
    NSEnumerator *folders = [byFolder keyEnumerator];
    NSString *folder;
    while ((folder = [folders nextObject]) != nil) {
        NSArray *names = [byFolder objectForKey:folder];
        NSInteger tag = 0;
        BOOL ok = [ws performFileOperation:NSWorkspaceRecycleOperation source:folder destination:@""
                                     files:names tag:&tag];
        if (!ok) {
            [failed setObject:names forKey:folder];
        }
    }
    if ([failed count] == 0) {
        return YES;
    }

    // NAS などゴミ箱が無い場所: Finder と同じく「すぐに削除」でよいか確認する
    NSInteger answer = NSRunAlertPanel(AFLocalized(@"The items can't be put in the Trash."),
                                       AFLocalized(@"Do you want to delete them immediately? You can't undo this action."),
                                       AFLocalized(@"Delete"), AFLocalized(@"Cancel"), nil);
    if (answer != NSAlertDefaultReturn) {
        return [pairs count] > 0;
    }
    folders = [failed keyEnumerator];
    while ((folder = [folders nextObject]) != nil) {
        NSInteger tag = 0;
        [ws performFileOperation:NSWorkspaceDestroyOperation source:folder destination:@""
                           files:[failed objectForKey:folder] tag:&tag];
    }
    return YES;
}

+ (void)copyPaths:(NSArray *)paths toFolder:(NSString *)folder duplicate:(BOOL)duplicate
           target:(id)target selector:(SEL)selector
{
    AFCopyJob *job = [[AFCopyJob alloc] init];   // 全部終わったら自分で release する
    job->sources = [paths mutableCopy];
    job->folder = [folder copy];
    job->duplicate = duplicate;
    job->target = [target retain];
    job->selector = selector;
    [job startNext];
}

+ (void)movePaths:(NSArray *)paths toFolder:(NSString *)folder
           target:(id)target selector:(SEL)selector
{
    AFCopyJob *job = [[AFCopyJob alloc] init];   // 全部終わったら自分で release する
    job->sources = [paths mutableCopy];
    job->folder = [folder copy];
    job->move = YES;
    job->target = [target retain];
    job->selector = selector;
    [job startNext];
}

+ (BOOL)path:(NSString *)path isOnSameVolumeAs:(NSString *)otherPath
{
    return [AFVolumeRootForPath(path) isEqualToString:AFVolumeRootForPath(otherPath)];
}

+ (void)writePathsToPasteboard:(NSArray *)paths
{
    NSPasteboard *pboard = [NSPasteboard generalPasteboard];
    [pboard declareTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil] owner:nil];
    [pboard setPropertyList:paths forType:NSFilenamesPboardType];
    // 他のアプリに貼り付けたときは、名前が入るようにする（Finder と同じ）
    [pboard setString:[[paths valueForKey:@"lastPathComponent"] componentsJoinedByString:@"\r"]
              forType:NSStringPboardType];
}

+ (NSArray *)pathsFromPasteboard
{
    NSPasteboard *pboard = [NSPasteboard generalPasteboard];
    if (![[pboard types] containsObject:NSFilenamesPboardType]) {
        return [NSArray array];
    }
    id list = [pboard propertyListForType:NSFilenamesPboardType];
    return [list isKindOfClass:[NSArray class]] ? list : [NSArray array];
}

@end

// ---------------------------------------------------------------------------
// 取り消し（⌘Z）とやり直し（⌘⇧Z）
//
// 取り消しの記録は、どのウインドウで操作したかに関係なくアプリで1つ（Finder と同じ）。
// 記録するのは「どこにあったものが、今どこにあるか」の組だけで、取り消すときは
// rename() で戻す。戻した操作を、やり直しとしてまた記録する。

@interface AFUndoTarget : NSObject
+ (AFUndoTarget *)sharedTarget;
@end

static NSUndoManager *gUndoManager = nil;

static void AFNotifyFoldersOfPaths(NSArray *paths)
{
    NSMutableSet *folders = [NSMutableSet set];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        [folders addObject:[path stringByDeletingLastPathComponent]];
    }
    e = [folders objectEnumerator];
    while ((path = [e nextObject]) != nil) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AFFolderContentsChangedNotification object:path];
    }
}

@implementation AFUndoTarget

+ (AFUndoTarget *)sharedTarget
{
    static AFUndoTarget *shared = nil;
    if (shared == nil) shared = [[AFUndoTarget alloc] init];
    return shared;
}

// pairs: [[戻す先, 今ある場所], ...] の項目を、戻す先へ移す
- (void)moveBack:(NSDictionary *)info
{
    NSArray *pairs = [info objectForKey:@"pairs"];
    NSString *actionName = [info objectForKey:@"name"];
    NSMutableArray *redoPairs = [NSMutableArray array];
    NSMutableArray *touched = [NSMutableArray array];
    NSMutableArray *slow = [NSMutableArray array];      // 別のボリューム（rename できない）
    NSEnumerator *e = [pairs objectEnumerator];
    NSArray *pair;
    while ((pair = [e nextObject]) != nil) {
        NSString *target = [pair objectAtIndex:0];
        NSString *current = [pair objectAtIndex:1];
        if (![[NSFileManager defaultManager] fileExistsAtPath:current]) continue;
        NSString *folder = [target stringByDeletingLastPathComponent];
        // 戻す先の名前がもう使われていたら（大文字小文字だけの名称変更は除く）、別の名前にする
        if ([[NSFileManager defaultManager] fileExistsAtPath:target]
            && ![[target lowercaseString] isEqualToString:[current lowercaseString]]) {
            target = [folder stringByAppendingPathComponent:
                      [AFFileOperations uniqueNameForName:[target lastPathComponent] inFolder:folder]];
        }
        if (rename([current fileSystemRepresentation], [target fileSystemRepresentation]) == 0) {
            [redoPairs addObject:[NSArray arrayWithObjects:current, target, nil]];
            [touched addObject:current];
            [touched addObject:target];
        } else if (errno == EXDEV) {
            [slow addObject:pair];
        }
    }
    // 別のボリュームから移したものは、コピーして消す形で戻す（これはやり直しの対象にしない）
    e = [slow objectEnumerator];
    while ((pair = [e nextObject]) != nil) {
        [AFFileOperations movePaths:[NSArray arrayWithObject:[pair objectAtIndex:1]]
                           toFolder:[[pair objectAtIndex:0] stringByDeletingLastPathComponent]
                             target:self selector:@selector(slowMoveFinished:)];
    }
    if ([redoPairs count] > 0) {
        [AFFileOperations registerUndoMoveBack:redoPairs actionName:actionName];
    }
    AFNotifyFoldersOfPaths(touched);
}

- (void)slowMoveFinished:(NSDictionary *)result
{
    AFNotifyFoldersOfPaths([[result objectForKey:@"paths"] arrayByAddingObjectsFromArray:[result objectForKey:@"sources"]]);
}

// paths をゴミ箱に入れる（コピーの取り消し、ゴミ箱から戻したもののやり直し）
- (void)trashAgain:(NSDictionary *)info
{
    NSArray *paths = [info objectForKey:@"paths"];
    NSMutableArray *existing = [NSMutableArray array];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) [existing addObject:path];
    }
    NSArray *pairs = [AFFileOperations trashPaths:existing failed:[NSMutableArray array]];
    if ([pairs count] > 0) {
        // ゴミ箱から戻すのが、そのやり直し（= moveBack で元の場所へ）
        [AFFileOperations registerUndoMoveBack:pairs actionName:[info objectForKey:@"name"]];
    }
    AFNotifyFoldersOfPaths(existing);
}

@end

@implementation AFFileOperations (Undo)

+ (NSUndoManager *)undoManager
{
    if (gUndoManager == nil) gUndoManager = [[NSUndoManager alloc] init];
    return gUndoManager;
}

+ (void)registerUndoMoveBack:(NSArray *)pairs actionName:(NSString *)name
{
    if ([pairs count] == 0) return;
    NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:pairs, @"pairs", name, @"name", nil];
    NSUndoManager *undo = [self undoManager];
    [undo registerUndoWithTarget:[AFUndoTarget sharedTarget] selector:@selector(moveBack:) object:info];
    [undo setActionName:name];
}

+ (void)registerUndoTrashPaths:(NSArray *)paths actionName:(NSString *)name
{
    if ([paths count] == 0) return;
    NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:paths, @"paths", name, @"name", nil];
    NSUndoManager *undo = [self undoManager];
    [undo registerUndoWithTarget:[AFUndoTarget sharedTarget] selector:@selector(trashAgain:) object:info];
    [undo setActionName:name];
}

@end
