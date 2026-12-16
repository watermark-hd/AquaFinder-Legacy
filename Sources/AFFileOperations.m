// AFFileOperations.m

#import "AFFileOperations.h"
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
    NSMutableArray *failedPaths;
    NSMutableSet *sourceFolders;  // 移動で中身が減ったフォルダ
    NSString *currentSource;
    NSString *currentDestination;
    FSFileOperationRef operation;
}
- (void)startNext;
- (void)currentFinishedWithError:(OSStatus)error;
@end

// FSPathCopyObjectAsync の進み具合の知らせ（メインスレッドの RunLoop で呼ばれる）
static void AFCopyStatusCallback(FSFileOperationRef fileOp, const char *currentItem,
                                 FSFileOperationStage stage, OSStatus error,
                                 CFDictionaryRef statusDictionary, void *info)
{
    if (stage == kFSOperationStageComplete) {
        AFCopyJob *job = (AFCopyJob *)info;
        [job currentFinishedWithError:error];
    }
}

@implementation AFCopyJob

- (id)init
{
    self = [super init];
    if (self) {
        createdPaths = [[NSMutableArray alloc] init];
        failedPaths = [[NSMutableArray alloc] init];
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
    [sourceFolders release];
    [currentSource release];
    [currentDestination release];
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
    if ([sources count] == 0) {
        NSDictionary *result = [NSDictionary dictionaryWithObjectsAndKeys:
            createdPaths, @"paths", failedPaths, @"errors", folder, @"folder",
            sourceFolders, @"sourceFolders", [NSNumber numberWithBool:move], @"move", nil];
        [target performSelector:selector withObject:result];
        [self release];   // copyPaths: で retain した分
        return;
    }

    [currentSource release];
    currentSource = [[sources objectAtIndex:0] copy];
    [sources removeObjectAtIndex:0];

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
                                           kFSFileOperationDefaultOptions, AFCopyStatusCallback, 1.0, &context);
        } else {
            status = FSPathCopyObjectAsync(operation, [currentSource fileSystemRepresentation],
                                           [folder fileSystemRepresentation], (CFStringRef)destName,
                                           kFSFileOperationDefaultOptions, AFCopyStatusCallback, 1.0, &context);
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

+ (BOOL)moveToTrash:(NSArray *)paths
{
    if ([paths count] == 0) return NO;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];

    // NSWorkspace はフォルダごとにまとめて渡す
    NSMutableDictionary *byFolder = [NSMutableDictionary dictionary];
    NSEnumerator *e = [paths objectEnumerator];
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
        return NO;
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
