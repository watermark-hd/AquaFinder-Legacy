// AFSidebarController.m

#import "AFSidebarController.h"
#import "AFIconTextCell.h"
#import "AFDragDrop.h"
#import "AFViewOptions.h"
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
    AFSetImageSize(item->icon, NSMakeSize(16, 16));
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
// 「場所」の一覧（パスの配列）は defaults に保存する

static NSString *const kPlacesDefaultsKey = @"AFSidebarPlaces";
static NSString *const AFSidebarPlacesChangedNotification = @"AFSidebarPlacesChanged";
static NSString *const AFSidebarRowPboardType = @"AFSidebarPlaceRowPboardType";

static NSArray *AFSidebarPlaces(void)
{
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kPlacesDefaultsKey];
    if (saved != nil) return saved;

    // 初期値: ホーム・デスクトップ・書類・アプリケーション
    NSMutableArray *paths = [NSMutableArray array];
    [paths addObject:NSHomeDirectory()];
    NSArray *found = NSSearchPathForDirectoriesInDomains(NSDesktopDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) [paths addObject:[found objectAtIndex:0]];
    found = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) [paths addObject:[found objectAtIndex:0]];
    [paths addObject:@"/Applications"];
    return paths;
}

static void AFSetSidebarPlaces(NSArray *paths)
{
    [[NSUserDefaults standardUserDefaults] setObject:paths forKey:kPlacesDefaultsKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFSidebarPlacesChangedNotification object:nil];
}

// paths を beforePath の前に入れる（nil なら最後）。すでにあるものはその位置へ移す。
static void AFInsertSidebarPlaces(NSArray *paths, NSString *beforePath)
{
    NSMutableArray *places = [[AFSidebarPlaces() mutableCopy] autorelease];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject]) != nil) {
        if (![p isEqualToString:beforePath]) [places removeObject:p];
    }
    NSUInteger index = beforePath != nil ? [places indexOfObject:beforePath] : NSNotFound;
    if (index == NSNotFound) index = [places count];
    e = [paths objectEnumerator];
    while ((p = [e nextObject]) != nil) {
        if ([places containsObject:p]) continue;   // beforePath 自身
        [places insertObject:p atIndex:index++];
    }
    AFSetSidebarPlaces(places);
}

void AFAddSidebarPlaces(NSArray *paths)
{
    NSMutableArray *added = [NSMutableArray array];
    NSArray *places = AFSidebarPlaces();
    NSEnumerator *e = [paths objectEnumerator];
    NSString *p;
    while ((p = [e nextObject]) != nil) {
        p = [p stringByStandardizingPath];
        if (![places containsObject:p] && ![added containsObject:p]) [added addObject:p];
    }
    if ([added count] > 0) AFInsertSidebarPlaces(added, nil);
}

static void AFRemoveSidebarPlace(NSString *path)
{
    NSMutableArray *places = [[AFSidebarPlaces() mutableCopy] autorelease];
    [places removeObject:path];
    AFSetSidebarPlaces(places);
}

// 「場所」に入れられるのはフォルダだけ（アプリなどのパッケージは除く）
static BOOL AFIsPlainFolder(NSString *path)
{
    BOOL isDir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] && isDir
        && ![[NSWorkspace sharedWorkspace] isFilePackageAtPath:path];
}

// ---------------------------------------------------------------------------
// 取り出しボタンのクリックを拾う表

@interface AFSidebarTableView : NSTableView
@end

@interface NSObject (AFSidebarTableViewDelegate)
- (BOOL)isEjectableRow:(NSInteger)row;
- (void)ejectRow:(NSInteger)row;
- (NSMenu *)menuForRow:(NSInteger)row;
- (BOOL)isDraggingPlace;
- (void)placeDragEndedAt:(NSPoint)screenPoint operation:(NSDragOperation)operation inside:(BOOL)inside;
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

// 右クリック（control-クリック）で「サイドバーから取り除く」
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [self rowAtPoint:point];
    if (row < 0) return nil;
    return [(id)[self delegate] menuForRow:row];
}

// 「場所」の並べ替えは同じ表の中だけ
- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)isLocal
{
    return isLocal ? (NSDragOperationMove | NSDragOperationGeneric) : NSDragOperationNone;
}

// ドラッグ中、サイドバーの外に出たら「煙」のカーソルにする（離すと消えることを示す）
- (void)draggedImage:(NSImage *)image movedTo:(NSPoint)screenPoint
{
    if ([NSTableView instancesRespondToSelector:@selector(draggedImage:movedTo:)]) {
        [super draggedImage:image movedTo:screenPoint];
    }
    if (![(id)[self delegate] isDraggingPlace]) return;
    NSRect visible = [self convertRect:[self visibleRect] toView:nil];
    visible.origin = [[self window] convertBaseToScreen:visible.origin];
    if (NSPointInRect([NSEvent mouseLocation], visible)) {
        [[NSCursor arrowCursor] set];
    } else {
        [[NSCursor disappearingItemCursor] set];
    }
}

// サイドバーの外に落としたら、その項目を取り除く（Finder と同じ）
- (void)draggedImage:(NSImage *)image endedAt:(NSPoint)screenPoint operation:(NSDragOperation)operation
{
    if ([NSTableView instancesRespondToSelector:@selector(draggedImage:endedAt:operation:)]) {
        [super draggedImage:image endedAt:screenPoint operation:operation];
    }
    NSRect visible = [self convertRect:[self visibleRect] toView:nil];
    visible.origin = [[self window] convertBaseToScreen:visible.origin];
    NSPoint mouse = [NSEvent mouseLocation];
    [(id)[self delegate] placeDragEndedAt:mouse operation:operation inside:NSPointInRect(mouse, visible)];
    [[NSCursor arrowCursor] set];
}

@end

@interface AFSidebarController (Private)
- (void)rebuildItemsWithVolumes:(NSArray *)volumes;
- (void)applyTextSize;
@end

@implementation AFSidebarController

static NSColor *AFSidebarBackgroundColor(void)
{
    // Snow Leopard のサイドバーの、青みがかった薄いグレー
    return [NSColor colorWithCalibratedRed:0.867 green:0.894 blue:0.918 alpha:1.0];
}

// 「場所」の行を作る。/Volumes の下はマウントされているときだけ出し、
// NAS の中はディスクに触らない（応答しない NAS で止まらないように）。
- (NSArray *)makePlaceItemsWithVolumes:(NSArray *)volumes
{
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *list = [NSMutableArray array];

    NSEnumerator *e = [AFSidebarPlaces() objectEnumerator];
    NSString *p;
    while ((p = [e nextObject]) != nil) {
        NSArray *parts = [p pathComponents];
        if ([parts count] >= 3 && [[parts objectAtIndex:1] isEqualToString:@"Volumes"]) {
            NSString *root = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]];
            AFVolumeInfo *volume = nil;
            NSEnumerator *ve = [volumes objectEnumerator];
            AFVolumeInfo *v;
            while ((v = [ve nextObject]) != nil) {
                if ([v->path isEqualToString:root]) volume = v;
            }
            if (volume == nil) continue;   // マウントされていない
            if (volume->isNetwork) {
                BOOL isRoot = [p isEqualToString:root];
                NSImage *icon = [ws iconForFileType:NSFileTypeForHFSTypeCode(isRoot ? 'srvr' : 'fldr')];
                NSString *title = isRoot ? volume->name : [p lastPathComponent];
                [list addObject:[AFSidebarItem itemWithTitle:title path:p icon:icon]];
                continue;
            }
        }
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
        placeItems = [[NSArray alloc] init];
        lastVolumes = [[NSArray alloc] init];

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
        // 「場所」の行はドラッグで並べ替えられる
        [tableView registerForDraggedTypes:[NSArray arrayWithObjects:NSFilenamesPboardType,
                                             AFSidebarRowPboardType, nil]];
        [tableView setVerticalMotionCanBeginDrag:YES];
        [scrollView setDocumentView:tableView];
        [scrollView setDrawsBackground:YES];
        [scrollView setBackgroundColor:AFSidebarBackgroundColor()];

        [self rebuildItemsWithVolumes:[NSArray array]];
        [self reloadVolumes];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(placesChanged:)
                                                     name:AFSidebarPlacesChangedNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(viewOptionsChanged:)
                                                     name:AFViewOptionsChangedNotification object:nil];
        [self applyTextSize];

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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [lastVolumes release];
    [draggedPlacePath release];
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

// 文字の大きさ（表示オプション）: 小 12・中 14・大 18。アイコンと行の高さも合わせる
- (CGFloat)iconSizeForText
{
    CGFloat size = AFSidebarTextSize();
    return size >= 18 ? 24 : (size >= 14 ? 18 : 16);
}

- (void)applyTextSize
{
    NSFont *font = [NSFont systemFontOfSize:AFSidebarTextSize()];
    CGFloat textHeight = AFLineHeightForFont(font) + 2;
    CGFloat iconHeight = [self iconSizeForText] + 4;
    [tableView setRowHeight:(textHeight > iconHeight ? textHeight : iconHeight)];
    [tableView reloadData];
}

- (void)viewOptionsChanged:(NSNotification *)note
{
    if ([[note object] isEqual:AFSidebarTextSizeKey]) [self applyTextSize];
}

- (void)placesChanged:(NSNotification *)note
{
    [self rebuildItemsWithVolumes:lastVolumes];
}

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
    if (volumes != lastVolumes) {
        [lastVolumes release];
        lastVolumes = [volumes retain];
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
    [placeItems release];
    placeItems = [[self makePlaceItemsWithVolumes:volumes] retain];
    firstPlaceRow = (NSInteger)[items count];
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
        [iconCell setIconSize:16];
        [iconCell setShowsEject:NO];
        [iconCell setLeftInset:4.0];
        [iconCell setFont:[NSFont boldSystemFontOfSize:AFSidebarTextSize() - 1]];
        [iconCell setTextColor:[NSColor colorWithCalibratedRed:0.44 green:0.49 blue:0.55 alpha:1.0]];
    } else {
        [iconCell setIcon:item->icon];
        [iconCell setShowsEject:item->ejectable];
        [iconCell setLeftInset:12.0];   // Snow Leopard のように見出しより一段下げる
        [iconCell setFont:[NSFont systemFontOfSize:AFSidebarTextSize()]];
        [iconCell setIconSize:[self iconSizeForText]];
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

- (BOOL)isPlaceRow:(NSInteger)row
{
    return row >= firstPlaceRow && row < (NSInteger)[items count];
}

// 「場所」の行をドラッグし始める（並べ替え・取り除き用。ファイルとしては渡さない）
- (BOOL)tableView:(NSTableView *)aTableView writeRowsWithIndexes:(NSIndexSet *)rowIndexes
     toPasteboard:(NSPasteboard *)pboard
{
    if ([rowIndexes count] != 1) return NO;
    NSInteger row = (NSInteger)[rowIndexes firstIndex];
    if (![self isPlaceRow:row]) return NO;
    NSString *path = ((AFSidebarItem *)[items objectAtIndex:row])->path;
    [pboard declareTypes:[NSArray arrayWithObject:AFSidebarRowPboardType] owner:nil];
    [pboard setString:path forType:AFSidebarRowPboardType];
    [draggedPlacePath release];
    draggedPlacePath = [path copy];
    return YES;
}

- (BOOL)isDraggingPlace
{
    return draggedPlacePath != nil;
}

- (void)placeDragEndedAt:(NSPoint)screenPoint operation:(NSDragOperation)operation inside:(BOOL)inside
{
    if (draggedPlacePath == nil) return;
    if (operation == NSDragOperationNone && !inside) {
        // 煙のアニメーションを出して取り除く
        NSShowAnimationEffect(NSAnimationEffectDisappearingItemDefault, screenPoint, NSZeroSize, nil, NULL, NULL);
        AFRemoveSidebarPlace(draggedPlacePath);
    }
    [draggedPlacePath release];
    draggedPlacePath = nil;
}

- (NSMenu *)menuForRow:(NSInteger)row
{
    if (![self isPlaceRow:row]) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSMenuItem *item = [menu addItemWithTitle:AFLocalized(@"Remove from Sidebar")
                                       action:@selector(removePlaceFromMenu:) keyEquivalent:@""];
    [item setTarget:self];
    [item setRepresentedObject:((AFSidebarItem *)[items objectAtIndex:row])->path];
    return menu;
}

- (void)removePlaceFromMenu:(id)sender
{
    AFRemoveSidebarPlace([sender representedObject]);
}

// 行の「あいだ」に落とす: 「場所」への追加・並べ替え。行の「上」に落とす: その中へコピー／移動。
- (NSDragOperation)tableView:(NSTableView *)aTableView validateDrop:(id <NSDraggingInfo>)info
                 proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation
{
    BOOL reorder = [[[info draggingPasteboard] types] containsObject:AFSidebarRowPboardType];
    // スプリングローディング: ボリュームや場所の行の上でしばらく待つと、そこを開く
    if (!reorder && operation == NSTableViewDropOn && row >= 0 && row < (NSInteger)[items count]
        && !((AFSidebarItem *)[items objectAtIndex:row])->isHeader) {
        [delegate springLoadHover:((AFSidebarItem *)[items objectAtIndex:row])->path];
    } else {
        [delegate springLoadHover:nil];
    }
    if (reorder && operation == NSTableViewDropOn && [self isPlaceRow:row]) {
        [aTableView setDropRow:row dropOperation:NSTableViewDropAbove];
        operation = NSTableViewDropAbove;
    }
    if (reorder || operation == NSTableViewDropAbove) {
        if (row < firstPlaceRow || row > (NSInteger)[items count]) return NSDragOperationNone;
        if (reorder) return NSDragOperationMove;
        NSArray *paths = AFPathsFromDraggingInfo(info);
        if ([paths count] == 0) return NSDragOperationNone;
        NSEnumerator *e = [paths objectEnumerator];
        NSString *p;
        while ((p = [e nextObject]) != nil) {
            if (!AFIsPlainFolder(p)) return NSDragOperationNone;
        }
        return NSDragOperationGeneric;
    }
    if (row < 0 || row >= (NSInteger)[items count]) return NSDragOperationNone;
    AFSidebarItem *item = [items objectAtIndex:row];
    if (item->isHeader || item->path == nil) return NSDragOperationNone;
    return [delegate dragOperationForDrop:info toFolder:item->path];
}

- (BOOL)tableView:(NSTableView *)aTableView acceptDrop:(id <NSDraggingInfo>)info
              row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation
{
    NSPasteboard *pboard = [info draggingPasteboard];
    if (operation == NSTableViewDropAbove) {
        NSString *before = [self isPlaceRow:row] ? ((AFSidebarItem *)[items objectAtIndex:row])->path : nil;
        if ([[pboard types] containsObject:AFSidebarRowPboardType]) {
            NSString *path = [pboard stringForType:AFSidebarRowPboardType];
            if (path == nil) return NO;
            AFInsertSidebarPlaces([NSArray arrayWithObject:path], before);
        } else {
            NSArray *paths = AFPathsFromDraggingInfo(info);
            NSMutableArray *standardized = [NSMutableArray array];
            NSEnumerator *e = [paths objectEnumerator];
            NSString *p;
            while ((p = [e nextObject]) != nil) [standardized addObject:[p stringByStandardizingPath]];
            AFInsertSidebarPlaces(standardized, before);
        }
        return YES;
    }
    if (row < 0 || row >= (NSInteger)[items count]) return NO;
    AFSidebarItem *item = [items objectAtIndex:row];
    if (item->isHeader || item->path == nil) return NO;
    return [delegate performDrop:info toFolder:item->path];
}

@end
