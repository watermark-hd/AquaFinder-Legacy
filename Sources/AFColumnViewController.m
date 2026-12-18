// AFColumnViewController.m

#import "AFColumnViewController.h"
#import "AFViewOptions.h"
#import "AFDirectoryLoader.h"
#import "AFFileEntry.h"
#import "AFDragDrop.h"
#import "AFFolderWatcher.h"

// ---------------------------------------------------------------------------
// カラム表示の1列（NSBrowser の中の NSMatrix）。NSBrowser には Tiger では
// ドラッグ＆ドロップの仕組みが無いので、列そのものを自前のクラスにして
//   - スペースで Quick Look、⌘↓で開く
//   - 項目をドラッグして他のフォルダ・他のアプリへ
//   - フォルダの行の上や列の中にファイルを落とす
// を受け持つ。

@interface AFBrowserMatrix : NSMatrix
{
    NSInteger dropRowPlusOne;   // ドラッグ中、落とし先として強調しているフォルダの行 + 1（0 なら無し）
    BOOL registeredForDrop;
}
@end

@interface AFBrowserMatrix (Private)
- (void)startDragWithEvent:(NSEvent *)event;
@end

@implementation AFBrowserMatrix

// 初期化メソッドは引数の型が OS によって違う（int / NSInteger / NSMatrixMode）ので上書きせず、
// ウインドウに入ったときにドロップを受け付ける登録をする
- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    [self setFocusRingType:NSFocusRingTypeNone];
    [self setDrawsBackground:NO];   // 背景は drawRect: で塗る（ラベルの色を下に描くため）
    if ([self window] != nil && !registeredForDrop) {
        registeredForDrop = YES;
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    }
}

- (AFColumnViewController *)controller
{
    NSView *view = [self superview];
    while (view != nil && ![view isKindOfClass:[NSBrowser class]]) {
        view = [view superview];
    }
    return (AFColumnViewController *)[(NSBrowser *)view delegate];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] == 1) {
        unichar c = [chars characterAtIndex:0];
        NSUInteger mods = [event modifierFlags]
            & (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask | NSShiftKeyMask);
        if (c == ' ' && mods == 0) {
            [NSApp sendAction:@selector(toggleQuickLook:) to:nil from:self];
            return;
        }
        if (c == NSDownArrowFunctionKey && mods == NSCommandKeyMask) {
            [NSApp sendAction:@selector(openSelection:) to:nil from:self];
            return;
        }
        if ((c == '\r' || c == 3) && mods == 0) {
            // Return で名前をその場で編集（Finder と同じ）
            [NSApp sendAction:@selector(renameSelection:) to:nil from:self];
            return;
        }
    }
    [super keyDown:event];
}

// ---------------------------------------------------------------------------
// ドラッグ元
//
// NSMatrix の mouseDown: はマウスを離すまで自分で追いかけてしまうので、先に
// 「ドラッグが始まるか、ただのクリックか」を見分けてから、クリックなら元の処理に渡す。

// 右クリック: その行を選んで（フォルダなら右に中身の列が開く）からメニューを出す
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    [[self window] makeFirstResponder:self];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = -1, column = -1;
    if ([self getRow:&row column:&column forPoint:point] && row >= 0) {
        NSCell *cell = [self cellAtRow:row column:0];
        if (![[self selectedCells] containsObject:cell]) {
            NSView *view = [self superview];
            while (view != nil && ![view isKindOfClass:[NSBrowser class]]) view = [view superview];
            NSBrowser *browser = (NSBrowser *)view;
            NSInteger browserColumn = [browser columnOfMatrix:self];
            if (browserColumn >= 0) {
                [browser selectRow:row inColumn:browserColumn];
                [[[self controller] delegate] columnViewDidChange:[self controller]];
            }
        }
    }
    return [[[self controller] delegate] contextMenuForView:self];
}

- (void)mouseDown:(NSEvent *)event
{
    if ([event modifierFlags] & NSControlKeyMask) {
        NSMenu *menu = [self menuForEvent:event];
        if (menu != nil) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    NSEvent *next = [NSApp nextEventMatchingMask:(NSLeftMouseDraggedMask | NSLeftMouseUpMask)
                                       untilDate:[NSDate distantFuture]
                                          inMode:NSEventTrackingRunLoopMode dequeue:YES];
    NSPoint start = [event locationInWindow];
    // 少し動いただけ（手ぶれ）はクリックとして扱う
    while ([next type] == NSLeftMouseDragged) {
        NSPoint now = [next locationInWindow];
        if (fabs(now.x - start.x) >= 4 || fabs(now.y - start.y) >= 4) break;
        next = [NSApp nextEventMatchingMask:(NSLeftMouseDraggedMask | NSLeftMouseUpMask)
                                  untilDate:[NSDate distantFuture]
                                     inMode:NSEventTrackingRunLoopMode dequeue:YES];
    }
    if ([next type] == NSLeftMouseUp) {
        // ただのクリック: 離したイベントを戻して、NSMatrix にふつうに処理させる
        [NSApp postEvent:next atStart:YES];
        [super mouseDown:event];
        return;
    }
    [self startDragWithEvent:event];
}

- (void)startDragWithEvent:(NSEvent *)event
{
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = -1, column = -1;
    if (![self getRow:&row column:&column forPoint:point]) return;
    NSCell *cell = [self cellAtRow:row column:0];
    if (cell == nil || [cell representedObject] == nil) return;

    // 選んでいない項目をつかんだら、それだけを選んでからドラッグする
    if (![[self selectedCells] containsObject:cell]) {
        [self selectCellAtRow:row column:0];
        [self sendAction:[self action] to:[self target]];   // NSBrowser に選択の変化を伝える
    }

    NSMutableArray *paths = [NSMutableArray array];
    NSEnumerator *e = [[self selectedCells] objectEnumerator];
    NSCell *selected;
    while ((selected = [e nextObject]) != nil) {
        AFFileEntry *entry = [selected representedObject];
        if (entry != nil) [paths addObject:[entry path]];
    }
    if ([paths count] == 0) return;

    NSPasteboard *pboard = [NSPasteboard pasteboardWithName:NSDragPboard];
    [pboard declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [pboard setPropertyList:paths forType:NSFilenamesPboardType];

    // ドラッグの絵: つかんだ項目のアイコン（32px、半透明）
    NSImage *icon = [[[[cell representedObject] largeIcon] copy] autorelease];
    AFSetImageSize(icon, NSMakeSize(32, 32));
    NSImage *dragImage = [[[NSImage alloc] initWithSize:NSMakeSize(32, 32)] autorelease];
    [dragImage lockFocus];
    [icon setFlipped:NO];
    [icon drawInRect:NSMakeRect(0, 0, 32, 32) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:0.6];
    [dragImage unlockFocus];

    // 上下反転したビュー（NSMatrix）では、絵の左下の点を渡す
    NSPoint origin = NSMakePoint(point.x - 16, point.y + 16);
    [self dragImage:dragImage at:origin offset:NSZeroSize event:event
         pasteboard:pboard source:self slideBack:YES];
}

- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)isLocal
{
    return AFDragSourceOperations;
}

// ---------------------------------------------------------------------------
// ドロップ先: フォルダの行の上ならそのフォルダ、それ以外ならこの列のフォルダ

- (NSString *)dropFolderForInfo:(id <NSDraggingInfo>)info operation:(NSDragOperation *)operation
                            row:(NSInteger *)outRow
{
    AFColumnViewController *controller = [self controller];
    id handler = [controller delegate];
    *outRow = -1;
    *operation = NSDragOperationNone;
    if (handler == nil) return nil;

    NSPoint point = [self convertPoint:[info draggingLocation] fromView:nil];
    NSInteger row = -1, column = -1;
    if ([self getRow:&row column:&column forPoint:point]) {
        AFFileEntry *entry = [[self cellAtRow:row column:0] representedObject];
        if (entry != nil && [entry isFolder]) {
            NSDragOperation op = [handler dragOperationForDrop:info toFolder:[entry path]];
            if (op != NSDragOperationNone) {
                *outRow = row;
                *operation = op;
                [handler springLoadHover:[entry path]];
                return [entry path];
            }
        }
    }
    [handler springLoadHover:nil];
    NSString *folder = [controller folderPathForMatrix:self];
    if (folder == nil) return nil;
    *operation = [handler dragOperationForDrop:info toFolder:folder];
    return folder;
}

- (void)setDropRow:(NSInteger)row
{
    if (row + 1 == dropRowPlusOne) return;
    dropRowPlusOne = row + 1;
    [self setNeedsDisplay:YES];
}

- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)info
{
    NSDragOperation op;
    NSInteger row;
    [self dropFolderForInfo:info operation:&op row:&row];
    [self setDropRow:row];
    return op;
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)info
{
    return [self draggingUpdated:info];
}

- (void)draggingExited:(id <NSDraggingInfo>)info
{
    [[[self controller] delegate] springLoadHover:nil];
    [self setDropRow:-1];
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)info
{
    NSDragOperation op;
    NSInteger row;
    NSString *folder = [self dropFolderForInfo:info operation:&op row:&row];
    [self setDropRow:-1];
    if (op == NSDragOperationNone || folder == nil) return NO;
    return [[[self controller] delegate] performDrop:info toFolder:folder];
}

- (void)concludeDragOperation:(id <NSDraggingInfo>)info
{
    [self setDropRow:-1];
}

// ラベルの形（左右が丸い）。NSBezierPath の角丸は 10.5 からなので自前で
static NSBezierPath *AFColumnLabelPath(NSRect rect)
{
    CGFloat r = rect.size.height / 2;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMinX(rect) + r, NSMidY(rect)) radius:r
                                 startAngle:90 endAngle:270];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMaxX(rect) - r, NSMidY(rect)) radius:r
                                 startAngle:270 endAngle:90];
    [path closePath];
    return path;
}

- (void)drawRect:(NSRect)rect
{
    // 背景は自分で塗り、その上にラベルの色を描いてからセルを描かせる
    // （NSMatrix に背景を塗らせると、ラベルの色が消えてしまう）
    [[NSColor whiteColor] set];
    NSRectFill(rect);
    NSInteger rows = [self numberOfRows];
    NSInteger row;
    for (row = 0; row < rows; row++) {
        NSRect cellFrame = [self cellFrameAtRow:row column:0];
        if (!NSIntersectsRect(cellFrame, rect)) continue;
        NSCell *cell = [self cellAtRow:row column:0];
        if ([cell isHighlighted] || [cell state] == NSOnState) continue;   // 選択中の行は青（灰色）のまま
        id entry = [cell representedObject];
        if (![entry respondsToSelector:@selector(labelIndex)]) continue;
        NSColor *color = AFLabelColor([entry labelIndex]);
        if (color == nil) continue;
        [color set];
        [AFColumnLabelPath(NSInsetRect(cellFrame, 2, 1)) fill];
    }
    [super drawRect:rect];
    // 落とし先のフォルダの行を枠で強調する（Finder と同じ）
    NSInteger dropRow = dropRowPlusOne - 1;
    if (dropRow >= 0 && dropRow < [self numberOfRows]) {
        NSRect cellRect = NSInsetRect([self cellFrameAtRow:dropRow column:0], 1, 1);
        [[NSColor colorWithCalibratedRed:0.22 green:0.46 blue:0.84 alpha:1.0] set];
        NSFrameRectWithWidth(cellRect, 2.0);
    }
}

@end

@interface AFColumnViewController (Private)
- (NSString *)pathForColumn:(NSInteger)column;
- (void)startLoadingPath:(NSString *)path;
- (NSArray *)entriesForColumn:(NSInteger)column;
- (void)unwatchAll;
@end

@implementation AFColumnViewController

- (id)initWithFrame:(NSRect)frame
{
    self = [super init];
    if (self) {
        listings = [[NSMutableDictionary alloc] init];
        freeBytesByPath = [[NSMutableDictionary alloc] init];
        pendingPaths = [[NSMutableSet alloc] init];
        watchedPaths = [[NSMutableSet alloc] init];
        textSize = 12;
        showsIcons = YES;

        browser = [[NSBrowser alloc] initWithFrame:frame];
        [browser setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [browser setTitled:NO];
        [browser setFocusRingType:NSFocusRingTypeNone];
        [browser setHasHorizontalScroller:YES];
        [browser setSeparatesColumns:YES];
        [browser setAllowsMultipleSelection:YES];
        [browser setAllowsEmptySelection:YES];
        [browser setMinColumnWidth:180];
        [browser setMaxVisibleColumns:8];
        [browser setMatrixClass:[AFBrowserMatrix class]];
        [browser setDelegate:(id)self];
        [browser setTarget:self];
        [browser setAction:@selector(browserClicked:)];
        // ダブルクリックは、手前にあるウインドウの「開く」へ（レスポンダチェーン経由）
        [browser setDoubleAction:@selector(browserDoubleClicked:)];
    }
    return self;
}

- (void)dealloc
{
    [iconRequests makeObjectsPerformSelector:@selector(cancel)];
    [iconRequests release];
    [self unwatchAll];
    [watchedPaths release];
    [browser setDelegate:nil];
    [browser release];
    [rootPath release];
    [listings release];
    [freeBytesByPath release];
    [pendingPaths release];
    [super dealloc];
}

- (NSView *)view
{
    return browser;
}

- (void)setDelegate:(id)aDelegate
{
    delegate = aDelegate;
}

- (void)unwatchAll
{
    NSEnumerator *e = [watchedPaths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        [[AFFolderWatcher sharedWatcher] unwatchPath:path];
    }
    [watchedPaths removeAllObjects];
}

- (void)invalidate
{
    [self unwatchAll];
    invalidated = YES;
    delegate = nil;
    [iconRequests makeObjectsPerformSelector:@selector(cancel)];
}

- (void)setRootPath:(NSString *)path
{
    if (rootPath != nil && [rootPath isEqualToString:path]) {
        return;
    }
    [rootPath release];
    rootPath = [path copy];
    [browser loadColumnZero];
    [delegate columnViewDidChange:self];
}

- (void)revealFolder:(NSString *)path
{
    if (rootPath == nil || path == nil) return;
    NSString *prefix = [rootPath isEqualToString:@"/"] ? @"/" : [rootPath stringByAppendingString:@"/"];
    if (![path isEqualToString:rootPath] && ![path hasPrefix:prefix]) {
        [self setRootPath:path];
        return;
    }
    // 一番左の列から順に、読み込み済みの列の中で該当する行を選んでいく
    NSArray *components = [[path substringFromIndex:[rootPath length]] pathComponents];
    NSString *current = rootPath;
    NSInteger column = 0;
    NSEnumerator *e = [components objectEnumerator];
    NSString *component;
    while ((component = [e nextObject]) != nil) {
        if ([component isEqualToString:@"/"]) continue;
        NSString *next = [current stringByAppendingPathComponent:component];
        NSArray *list = [listings objectForKey:current];
        NSUInteger count = [list count], i;
        NSUInteger found = NSNotFound;
        for (i = 0; i < count; i++) {
            if ([[[list objectAtIndex:i] path] isEqualToString:next]) { found = i; break; }
        }
        if (found == NSNotFound) break;
        [browser selectRow:(NSInteger)found inColumn:column];
        current = next;
        column++;
    }
    if (column == 0 && ![path isEqualToString:rootPath]) {
        [self setRootPath:path];   // 読み込みが間に合っていなければ、そこを一番左に
        return;
    }
    // それより右の列は閉じる（もっと深いところから戻ってきたとき）
    if (column == 0) [[browser matrixInColumn:0] deselectAllCells];
    if ([browser lastColumn] > column) [browser setLastColumn:column];
    [delegate columnViewDidChange:self];
}

- (void)refreshFolder:(NSString *)path
{
    if ([listings objectForKey:path] == nil) return;   // 表示していないフォルダ
    [listings removeObjectForKey:path];
    [self startLoadingPath:path];
}

- (CGFloat)textSize
{
    return textSize;
}

- (void)setTextSize:(CGFloat)size showsIcons:(BOOL)flag
{
    if (size == textSize && flag == showsIcons) return;
    textSize = size;
    showsIcons = flag;
    // 行の高さは、NSBrowser が列を作るときに見本のセルの大きさから決める。
    // アイコンを出すなら16pxの画像も入れておき、高さに含めさせる
    NSCell *prototype = [browser cellPrototype];
    [prototype setFont:[NSFont systemFontOfSize:size]];
    static NSImage *blank = nil;
    if (blank == nil) blank = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
    [prototype setImage:(flag ? blank : nil)];
    [browser setCellPrototype:prototype];
    if (rootPath == nil) return;
    // 読んだ中身はそのままで、列を作り直す
    NSString *selectedPath = [browser path];
    [browser loadColumnZero];
    if (selectedPath != nil && [selectedPath length] > 1) {
        [browser setPath:selectedPath];
    }
}

- (void)reload
{
    if (rootPath == nil) return;
    // 今の選択を覚えておき、読み直したあとで同じ場所まで開き直す
    NSString *selectedPath = [browser path];
    [self unwatchAll];
    [listings removeAllObjects];
    [freeBytesByPath removeAllObjects];
    [browser loadColumnZero];
    if (selectedPath != nil && [selectedPath length] > 1) {
        [browser setPath:selectedPath];
    }
}

// ---------------------------------------------------------------------------
// 列ごとのフォルダ

- (NSString *)pathForColumn:(NSInteger)column
{
    if (column == 0) {
        return rootPath;
    }
    NSCell *cell = [browser selectedCellInColumn:column - 1];
    AFFileEntry *entry = [cell representedObject];
    return [entry path];
}

- (NSArray *)entriesForColumn:(NSInteger)column
{
    NSString *path = [self pathForColumn:column];
    return path ? [listings objectForKey:path] : nil;
}

- (void)startLoadingPath:(NSString *)path
{
    if (path == nil || [pendingPaths containsObject:path]) return;
    [pendingPaths addObject:path];
    [AFDirectoryLoader loadPath:path generation:0 target:self selector:@selector(listingLoaded:)];
}

- (void)listingLoaded:(AFDirectoryListing *)listing
{
    NSString *path = [listing path];
    [pendingPaths removeObject:path];
    if (invalidated) return;

    NSArray *columnEntries = AFEntriesWithLocalizedNames([listing entries], path);
    // ローカルの列のフォルダは変化を監視する（NAS は監視できない）
    if ([listing succeeded] && ![listing onNetworkVolume] && ![watchedPaths containsObject:path]) {
        // 開いたフォルダを全部見張り続けるとファイル記述子が足りなくなる（Tiger は 256 まで）。
        // 多くなったら、今の列に出ていないフォルダの監視はやめる（その中身の記憶も捨てる）
        if ([watchedPaths count] >= 32) {
            NSMutableSet *visible = [NSMutableSet set];
            NSInteger c;
            for (c = 0; c <= [browser lastColumn]; c++) {
                NSString *columnPath = [self pathForColumn:c];
                if (columnPath != nil) [visible addObject:columnPath];
            }
            NSEnumerator *e = [[[watchedPaths copy] autorelease] objectEnumerator];
            NSString *old;
            while ((old = [e nextObject]) != nil) {
                if (![visible containsObject:old]) {
                    [[AFFolderWatcher sharedWatcher] unwatchPath:old];
                    [watchedPaths removeObject:old];
                    [listings removeObjectForKey:old];
                }
            }
        }
        [watchedPaths addObject:path];
        [[AFFolderWatcher sharedWatcher] watchPath:path];
    }
    [listings setObject:columnEntries forKey:path];
    // 本物のアイコンは裏で作って、届いたら列のセルの絵を差し替える
    if (iconRequests == nil) iconRequests = [[NSMutableArray alloc] init];
    // 終わった依頼は捨てる
    NSInteger i;
    for (i = (NSInteger)[iconRequests count] - 1; i >= 0; i--) {
        if ([[iconRequests objectAtIndex:i] isFinished]) [iconRequests removeObjectAtIndex:i];
    }
    [iconRequests addObject:AFLoadIconsInBackground(columnEntries, self, @selector(iconsLoaded:))];
    [freeBytesByPath setObject:[NSNumber numberWithUnsignedLongLong:[listing freeBytes]] forKey:path];

    // このフォルダを表示している列だけ描き直す
    NSInteger last = [browser lastColumn];
    NSInteger column;
    for (column = 0; column <= last; column++) {
        NSString *columnPath = [self pathForColumn:column];
        if (columnPath != nil && [columnPath isEqualToString:path]) {
            [browser reloadColumn:column];
            break;
        }
    }
    [delegate columnViewDidChange:self];
}

- (void)iconsLoaded:(AFIconLoadRequest *)request
{
    if (invalidated) return;
    NSInteger last = [browser lastColumn];
    NSInteger column;
    for (column = 0; column <= last; column++) {
        NSMatrix *matrix = [browser matrixInColumn:column];
        NSEnumerator *e = [[matrix cells] objectEnumerator];
        NSCell *cell;
        while ((cell = [e nextObject]) != nil) {
            AFFileEntry *entry = [cell representedObject];
            if (showsIcons && entry != nil && [cell image] != [entry icon]) [cell setImage:[entry icon]];
        }
        [matrix setNeedsDisplay:YES];
    }
}

// ---------------------------------------------------------------------------
// NSBrowser のデリゲート

- (NSInteger)browser:(NSBrowser *)sender numberOfRowsInColumn:(NSInteger)column
{
    NSString *path = [self pathForColumn:column];
    if (path == nil) return 0;
    NSArray *list = [listings objectForKey:path];
    if (list == nil) {
        [self startLoadingPath:path];
        return 0;
    }
    return (NSInteger)[list count];
}

- (void)browser:(NSBrowser *)sender willDisplayCell:(id)cell atRow:(NSInteger)row column:(NSInteger)column
{
    NSArray *list = [self entriesForColumn:column];
    if (list == nil || row >= (NSInteger)[list count]) return;
    AFFileEntry *entry = [list objectAtIndex:row];
    [cell setStringValue:[entry name]];
    [cell setRepresentedObject:entry];
    [cell setLeaf:![entry isFolder]];
    [cell setImage:(showsIcons ? [entry icon] : nil)];
    [cell setFont:[NSFont systemFontOfSize:textSize]];
}

- (void)browserClicked:(id)sender
{
    [delegate columnViewDidChange:self];
}

- (void)browserDoubleClicked:(id)sender
{
    // フォルダは1クリックで右に列が開くので、ダブルクリックで開くのはファイルだけ
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 1 && [[selected objectAtIndex:0] isFolder]) {
        return;
    }
    [NSApp sendAction:@selector(openSelection:) to:nil from:self];
}

// ---------------------------------------------------------------------------

- (NSArray *)selectedEntries
{
    NSMutableArray *result = [NSMutableArray array];
    NSEnumerator *e = [[browser selectedCells] objectEnumerator];
    NSCell *cell;
    while ((cell = [e nextObject]) != nil) {
        id entry = [cell representedObject];
        if (entry != nil) {
            [result addObject:entry];
        }
    }
    return result;
}

- (NSArray *)entriesOfSelectedColumn
{
    NSInteger column = [browser selectedColumn];
    if (column < 0) return [NSArray array];
    NSArray *list = [self entriesForColumn:column];
    return list != nil ? list : [NSArray array];
}

- (NSMatrix *)matrixOfSingleSelection:(NSInteger *)row
{
    NSInteger column = [browser selectedColumn];
    if (column < 0) return nil;
    NSMatrix *matrix = [browser matrixInColumn:column];
    if ([[matrix selectedCells] count] != 1) return nil;
    *row = [matrix selectedRow];
    return *row >= 0 ? matrix : nil;
}

- (NSString *)folderPathForMatrix:(NSMatrix *)matrix
{
    NSInteger column = [browser columnOfMatrix:matrix];
    if (column < 0) return nil;
    return [self pathForColumn:column];
}

- (id)delegate
{
    return delegate;
}

- (NSString *)deepestFolderPath
{
    // 選んでいるのがフォルダならその中、ファイルならそれが入っているフォルダ
    NSInteger column = [browser lastColumn];
    while (column > 0 && [self pathForColumn:column] == nil) {
        column--;
    }
    return [self pathForColumn:column];
}

- (NSUInteger)deepestFolderItemCount
{
    NSArray *list = [listings objectForKey:[self deepestFolderPath]];
    return [list count];
}

- (unsigned long long)deepestFolderFreeBytes
{
    return [[freeBytesByPath objectForKey:[self deepestFolderPath]] unsignedLongLongValue];
}

@end
