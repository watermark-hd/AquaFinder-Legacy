// AFSidebarController.m

#import "AFSidebarController.h"
#import "AFIconTextCell.h"
#import "AFDragDrop.h"
#import <CoreServices/CoreServices.h>
#include <dirent.h>
#include <sys/param.h>
#include <sys/mount.h>
#include <stdlib.h>

// ---------------------------------------------------------------------------
// サイドバーの1行

@interface AFSidebarItem : NSObject
{
@public
    NSString *title;
    NSString *path;     // 見出し行では nil
    NSImage *icon;
    BOOL isHeader;
    BOOL ejectable;     // 右端に取り出しボタンを出す
}
+ (AFSidebarItem *)headerWithTitle:(NSString *)title;
+ (AFSidebarItem *)itemWithTitle:(NSString *)title path:(NSString *)path icon:(NSImage *)icon;
@end

@implementation AFSidebarItem

+ (AFSidebarItem *)headerWithTitle:(NSString *)aTitle
{
    AFSidebarItem *item = [[[AFSidebarItem alloc] init] autorelease];
    item->title = [aTitle copy];
    item->isHeader = YES;
    return item;
}

+ (AFSidebarItem *)itemWithTitle:(NSString *)aTitle path:(NSString *)aPath icon:(NSImage *)anIcon
{
    AFSidebarItem *item = [[[AFSidebarItem alloc] init] autorelease];
    item->title = [aTitle copy];
    item->path = [aPath copy];
    item->icon = [anIcon copy];
    [item->icon setSize:NSMakeSize(16, 16)];
    return item;
}

- (void)dealloc
{
    [title release];
    [path release];
    [icon release];
    [super dealloc];
}

@end

// ---------------------------------------------------------------------------
// ボリュームを調べた結果（バックグラウンドスレッドで作る）

@interface AFVolumeInfo : NSObject
{
@public
    NSString *path;     // 起動ディスクは "/"
    NSString *name;
    BOOL isNetwork;
    BOOL isBoot;
}
@end

@implementation AFVolumeInfo
- (void)dealloc
{
    [path release];
    [name release];
    [super dealloc];
}
@end

// ---------------------------------------------------------------------------

static NSMutableDictionary *gVolumeNames = nil;
static NSMutableSet *gEjectableVolumes = nil;

NSString *AFVolumeDisplayName(NSString *mountPath)
{
    return [gVolumeNames objectForKey:mountPath];
}

BOOL AFIsEjectableVolume(NSString *mountPath)
{
    return mountPath != nil && [gEjectableVolumes containsObject:mountPath];
}

// ---------------------------------------------------------------------------
// 取り出し
// FSEjectVolumeAsync / FSUnmountVolumeAsync は 10.2 からあり、終わるとメインの
// ランループでコールバックが呼ばれる（取り出し中に画面が止まらない）。

static void AFEjectFinished(FSVolumeOperation op, void *clientData, OSStatus err,
                            FSVolumeRefNum volume, pid_t dissenter)
{
    NSString *name = (NSString *)clientData;
    if (err != noErr) {
        NSRunAlertPanel([NSString stringWithFormat:AFLocalized(@"The disk \"%@\" couldn't be ejected."), name],
                        @"%@", AFLocalized(@"OK"), nil, nil,
                        AFLocalized(@"One or more items on the disk may be in use."));
    }
    [name release];
    FSDisposeVolumeOperation(op);
}

void AFEjectVolume(NSString *mountPath)
{
    if (!AFIsEjectableVolume(mountPath)) return;
    NSString *name = AFVolumeDisplayName(mountPath);
    if (name == nil) name = [[NSFileManager defaultManager] displayNameAtPath:mountPath];

    FSRef ref;
    FSCatalogInfo info;
    FSVolumeOperation op;
    if (FSPathMakeRef((const UInt8 *)[mountPath fileSystemRepresentation], &ref, NULL) != noErr
        || FSGetCatalogInfo(&ref, kFSCatInfoVolume, &info, NULL, NULL, NULL) != noErr
        || FSCreateVolumeOperation(&op) != noErr) {
        NSBeep();
        return;
    }
    static FSVolumeEjectUPP ejectUPP = NULL;
    static FSVolumeUnmountUPP unmountUPP = NULL;
    if (ejectUPP == NULL) {
        ejectUPP = NewFSVolumeEjectUPP(AFEjectFinished);
        unmountUPP = NewFSVolumeUnmountUPP(AFEjectFinished);
    }
    void *context = [name copy];   // コールバックで release する
    OSStatus err;
    if ([gVolumeNames objectForKey:mountPath] != nil) {
        // NAS は「取り出す」＝接続を解除する
        err = FSUnmountVolumeAsync(info.volume, 0, op, context, unmountUPP,
                                   CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
    } else {
        err = FSEjectVolumeAsync(info.volume, 0, op, context, ejectUPP,
                                 CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
    }
    if (err != noErr) {
        AFEjectFinished(op, context, err, info.volume, 0);
    }
}

// ---------------------------------------------------------------------------
// 取り出しボタンのクリックを拾う表

@interface AFSidebarTableView : NSTableView
@end

@interface NSObject (AFSidebarTableViewDelegate)
- (BOOL)isEjectableRow:(NSInteger)row;
- (void)ejectRow:(NSInteger)row;
@end

@implementation AFSidebarTableView

- (void)mouseDown:(NSEvent *)event
{
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [self rowAtPoint:point];
    id controller = [self delegate];
    if (row >= 0 && [controller isEjectableRow:row]) {
        NSRect cellFrame = [self frameOfCellAtColumn:0 row:row];
        if (NSPointInRect(point, [AFIconTextCell ejectRectForFrame:cellFrame])) {
            [controller ejectRow:row];
            return;
        }
    }
    [super mouseDown:event];
}

@end

@interface AFSidebarController (Private)
- (void)rebuildItemsWithVolumes:(NSArray *)volumes;
@end

@implementation AFSidebarController

static NSColor *AFSidebarBackgroundColor(void)
{
    // Snow Leopard のサイドバーの、青みがかった薄いグレー
    return [NSColor colorWithCalibratedRed:0.867 green:0.894 blue:0.918 alpha:1.0];
}

- (NSArray *)makePlaceItems
{
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *list = [NSMutableArray array];
    NSMutableArray *paths = [NSMutableArray array];

    [paths addObject:NSHomeDirectory()];
    NSArray *found = NSSearchPathForDirectoriesInDomains(NSDesktopDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) [paths addObject:[found objectAtIndex:0]];
    found = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) [paths addObject:[found objectAtIndex:0]];
    [paths addObject:@"/Applications"];

    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject]) != nil) {
        if (![fm fileExistsAtPath:p]) continue;
        // displayNameAtPath で「デスクトップ」「書類」などの日本語名になる
        [list addObject:[AFSidebarItem itemWithTitle:[fm displayNameAtPath:p] path:p icon:[ws iconForFile:p]]];
    }
    return list;
}

- (id)initWithFrame:(NSRect)frame
{
    self = [super init];
    if (self) {
        items = [[NSMutableArray alloc] init];
        placeItems = [[self makePlaceItems] retain];

        scrollView = [[NSScrollView alloc] initWithFrame:frame];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setAutohidesScrollers:YES];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

        NSSize contentSize = [scrollView contentSize];
        tableView = [[AFSidebarTableView alloc] initWithFrame:NSMakeRect(0, 0, contentSize.width, contentSize.height)];
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"title"];
        AFIconTextCell *cell = [[AFIconTextCell alloc] initTextCell:@""];
        [cell setLineBreakMode:NSLineBreakByTruncatingTail];
        [column setDataCell:cell];
        [cell release];
        [column setEditable:NO];
        [column setWidth:contentSize.width];
        [column setResizingMask:NSTableColumnAutoresizingMask];
        [tableView addTableColumn:column];
        [column release];

        [tableView setHeaderView:nil];
        [tableView setBackgroundColor:AFSidebarBackgroundColor()];
        [tableView setRowHeight:20.0];
        [tableView setIntercellSpacing:NSMakeSize(0, 2)];
        [tableView setColumnAutoresizingStyle:NSTableViewUniformColumnAutoresizingStyle];
        [tableView setFocusRingType:NSFocusRingTypeNone];
        [tableView setDataSource:(id)self];
        [tableView setDelegate:(id)self];
        // ファイルをボリュームや場所の上に落とせるようにする
        [tableView registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
        [scrollView setDocumentView:tableView];
        [scrollView setDrawsBackground:YES];
        [scrollView setBackgroundColor:AFSidebarBackgroundColor()];

        [self rebuildItemsWithVolumes:[NSArray array]];
        [self reloadVolumes];

        // マウント・取り出しでボリューム一覧を更新する
        NSNotificationCenter *nc = [[NSWorkspace sharedWorkspace] notificationCenter];
        [nc addObserver:self selector:@selector(volumesChanged:) name:NSWorkspaceDidMountNotification object:nil];
        [nc addObserver:self selector:@selector(volumesChanged:) name:NSWorkspaceDidUnmountNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [tableView setDataSource:nil];
    [tableView setDelegate:nil];
    [tableView release];
    [scrollView release];
    [items release];
    [placeItems release];
    [super dealloc];
}

- (NSView *)view
{
    return scrollView;
}

- (void)setDelegate:(id)aDelegate
{
    delegate = aDelegate;
}

// ---------------------------------------------------------------------------
// ボリュームの一覧（/Volumes の中身）を別スレッドで調べる。
// 応答しない NAS があると statfs が長く止まることがあるので、メインスレッドでは呼ばない。

- (void)volumesChanged:(NSNotification *)note
{
    [self reloadVolumes];
}

- (void)reloadVolumes
{
    scanGeneration++;
    NSArray *request = [NSArray arrayWithObjects:self, [NSNumber numberWithInt:scanGeneration], nil];
    [NSThread detachNewThreadSelector:@selector(scanVolumesInBackground:) toTarget:[self class] withObject:request];
}

+ (void)scanVolumesInBackground:(NSArray *)request
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableArray *volumes = [NSMutableArray array];
    BOOL sawBoot = NO;

    DIR *dir = opendir("/Volumes");
    if (dir != NULL) {
        struct dirent *entry;
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.') continue;
            NSString *name = [NSString stringWithUTF8String:entry->d_name];
            if (name == nil) continue;
            NSString *path = [@"/Volumes" stringByAppendingPathComponent:name];

            AFVolumeInfo *info = [[[AFVolumeInfo alloc] init] autorelease];
            info->name = [[name precomposedStringWithCanonicalMapping] copy];

            // /Volumes/Macintosh HD は起動ディスク("/")へのシンボリックリンク
            char resolved[PATH_MAX];
            if (realpath([path fileSystemRepresentation], resolved) != NULL && strcmp(resolved, "/") == 0) {
                info->path = [@"/" copy];
                info->isBoot = YES;
                sawBoot = YES;
            } else {
                info->path = [path copy];
                struct statfs fs;
                if (statfs([path fileSystemRepresentation], &fs) == 0) {
                    info->isNetwork = (fs.f_flags & MNT_LOCAL) == 0;
                    if (info->isNetwork) {
                        // Tiger は NAS を /Volumes/192.168.11.1 のような名前でマウントするので、
                        // 本当の共有名はマウント元（//WORKGROUP;user@server/DISK1_PT1）の最後から取る
                        NSString *from = [NSString stringWithUTF8String:fs.f_mntfromname];
                        NSString *share = [[from lastPathComponent]
                            stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
                        if ([share length] > 0) {
                            [info->name release];
                            info->name = [[share precomposedStringWithCanonicalMapping] copy];
                        }
                    }
                }
            }
            [volumes addObject:info];
        }
        closedir(dir);
    }

    if (!sawBoot) {
        // /Volumes に起動ディスクのリンクが無い環境でも、必ず先頭に出す
        AFVolumeInfo *boot = [[[AFVolumeInfo alloc] init] autorelease];
        boot->path = [@"/" copy];
        boot->name = nil;
        boot->isBoot = YES;
        [volumes addObject:boot];
    }

    NSArray *result = [NSArray arrayWithObjects:[request objectAtIndex:1], volumes, nil];
    [[request objectAtIndex:0] performSelectorOnMainThread:@selector(volumesScanned:) withObject:result waitUntilDone:NO];
    [pool release];
}

- (void)volumesScanned:(NSArray *)result
{
    if ([[result objectAtIndex:0] intValue] != scanGeneration) {
        return; // もっと新しい調べ直しが走っている
    }
    [self rebuildItemsWithVolumes:[result objectAtIndex:1]];
}

- (void)rebuildItemsWithVolumes:(NSArray *)volumes
{
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *selectedPath = nil;
    NSInteger selectedRow = [tableView selectedRow];
    if (selectedRow >= 0 && selectedRow < (NSInteger)[items count]) {
        selectedPath = [[((AFSidebarItem *)[items objectAtIndex:selectedRow])->path retain] autorelease];
    }

    if (gVolumeNames == nil) {
        gVolumeNames = [[NSMutableDictionary alloc] init];
    }
    [gVolumeNames removeAllObjects];
    if (gEjectableVolumes == nil) {
        gEjectableVolumes = [[NSMutableSet alloc] init];
    }
    [gEjectableVolumes removeAllObjects];

    NSMutableArray *devices = [NSMutableArray array];
    NSMutableArray *shared = [NSMutableArray array];
    NSEnumerator *e = [volumes objectEnumerator];
    AFVolumeInfo *info;
    while ((info = [e nextObject]) != nil) {
        if (info->isNetwork) {
            // NAS は本物のアイコンを読みに行かず、サーバの汎用アイコンにする
            NSImage *icon = [ws iconForFileType:NSFileTypeForHFSTypeCode('srvr')];
            AFSidebarItem *item = [AFSidebarItem itemWithTitle:info->name path:info->path icon:icon];
            item->ejectable = YES;
            [shared addObject:item];
            [gVolumeNames setObject:info->name forKey:info->path];
            [gEjectableVolumes addObject:info->path];
        } else {
            NSString *title = info->isBoot ? [fm displayNameAtPath:@"/"] : info->name;
            AFSidebarItem *item = [AFSidebarItem itemWithTitle:title path:info->path icon:[ws iconForFile:info->path]];
            if (info->isBoot) {
                [devices insertObject:item atIndex:0];
            } else {
                item->ejectable = YES;
                [devices addObject:item];
                [gEjectableVolumes addObject:info->path];
            }
        }
    }

    [items removeAllObjects];
    [items addObject:[AFSidebarItem headerWithTitle:AFLocalized(@"DEVICES")]];
    [items addObjectsFromArray:devices];
    if ([shared count] > 0) {
        [items addObject:[AFSidebarItem headerWithTitle:AFLocalized(@"SHARED")]];
        [items addObjectsFromArray:shared];
    }
    [items addObject:[AFSidebarItem headerWithTitle:AFLocalized(@"PLACES")]];
    [items addObjectsFromArray:placeItems];

    suppressSelectionCallback = YES;
    [tableView reloadData];
    [self highlightPath:selectedPath];
    suppressSelectionCallback = NO;
}

- (void)highlightPath:(NSString *)path
{
    BOOL wasSuppressed = suppressSelectionCallback;
    suppressSelectionCallback = YES;
    NSUInteger count = [items count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        AFSidebarItem *item = [items objectAtIndex:i];
        if (!item->isHeader && path != nil && [item->path isEqualToString:path]) {
            [tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            suppressSelectionCallback = wasSuppressed;
            return;
        }
    }
    [tableView deselectAll:nil];
    suppressSelectionCallback = wasSuppressed;
}

// ---------------------------------------------------------------------------
// NSTableView のデータソース／デリゲート

- (NSInteger)numberOfRowsInTableView:(NSTableView *)aTableView
{
    return (NSInteger)[items count];
}

- (id)tableView:(NSTableView *)aTableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    AFSidebarItem *item = [items objectAtIndex:row];
    return item->isHeader ? [item->title uppercaseString] : item->title;
}

- (void)tableView:(NSTableView *)aTableView willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    AFSidebarItem *item = [items objectAtIndex:row];
    AFIconTextCell *iconCell = (AFIconTextCell *)cell;
    if (item->isHeader) {
        // 見出し: 小さい太字のグレー
        [iconCell setIcon:nil];
        [iconCell setShowsEject:NO];
        [iconCell setLeftInset:4.0];
        [iconCell setFont:[NSFont boldSystemFontOfSize:11.0]];
        [iconCell setTextColor:[NSColor colorWithCalibratedRed:0.44 green:0.49 blue:0.55 alpha:1.0]];
    } else {
        [iconCell setIcon:item->icon];
        [iconCell setShowsEject:item->ejectable];
        [iconCell setLeftInset:12.0];   // Snow Leopard のように見出しより一段下げる
        [iconCell setFont:[NSFont systemFontOfSize:12.0]];
        [iconCell setTextColor:[NSColor blackColor]];
    }
}

- (BOOL)tableView:(NSTableView *)aTableView shouldSelectRow:(NSInteger)row
{
    return !((AFSidebarItem *)[items objectAtIndex:row])->isHeader;
}

- (void)tableViewSelectionDidChange:(NSNotification *)note
{
    if (suppressSelectionCallback) return;
    NSInteger row = [tableView selectedRow];
    if (row < 0) return;
    AFSidebarItem *item = [items objectAtIndex:row];
    if (!item->isHeader && item->path != nil) {
        [delegate sidebar:self didSelectPath:item->path];
    }
}

- (BOOL)isEjectableRow:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[items count]) return NO;
    return ((AFSidebarItem *)[items objectAtIndex:row])->ejectable;
}

- (void)ejectRow:(NSInteger)row
{
    if (![self isEjectableRow:row]) return;
    AFEjectVolume(((AFSidebarItem *)[items objectAtIndex:row])->path);
}

// ---------------------------------------------------------------------------
// ドロップ先（ボリュームや「場所」の行の上に落とす）

- (NSDragOperation)tableView:(NSTableView *)aTableView validateDrop:(id <NSDraggingInfo>)info
                 proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation
{
    if (row < 0 || row >= (NSInteger)[items count] || operation != NSTableViewDropOn) {
        return NSDragOperationNone;   // 行と行のあいだ（並べ替え）は受け付けない
    }
    AFSidebarItem *item = [items objectAtIndex:row];
    if (item->isHeader || item->path == nil) return NSDragOperationNone;
    return [delegate dragOperationForDrop:info toFolder:item->path];
}

- (BOOL)tableView:(NSTableView *)aTableView acceptDrop:(id <NSDraggingInfo>)info
              row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation
{
    if (row < 0 || row >= (NSInteger)[items count]) return NO;
    AFSidebarItem *item = [items objectAtIndex:row];
    if (item->isHeader || item->path == nil) return NO;
    return [delegate performDrop:info toFolder:item->path];
}

@end
