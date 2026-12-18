// AFBrowserWindowController.m

#import "AFBrowserWindowController.h"
#import "AFSidebarController.h"
#import "AFDirectoryLoader.h"
#import "AFFileEntry.h"
#import "AFFormatters.h"
#import "AFIconTextCell.h"
#import "AFColumnViewController.h"
#import "AFIconView.h"
#import "AFFileOperations.h"
#import "AFRenameSheet.h"
#import "AFInfoPanelController.h"
#import "AFDragDrop.h"
#import "AFPreviewPanel.h"
#import "AFFolderWatcher.h"
#import "AFInlineNameEditor.h"
#import "AFViewOptions.h"
#import "AFSummaryPanel.h"
#import "AFMenus.h"

static NSString * const kNavigationItemID = @"AFNavigationItem";
static NSString * const kViewModeItemID = @"AFViewModeItem";
static NSString * const kSearchItemID = @"AFSearchItem";
static NSString * const kViewModeDefaultsKey = @"AFViewMode";
static NSString * const kSortKeyDefaultsKey = @"AFSortKey";
static NSString * const kSortAscendingDefaultsKey = @"AFSortAscending";
static const CGFloat kSidebarWidth = 170.0;
static const CGFloat kStatusBarHeight = 22.0;

// ---------------------------------------------------------------------------
// Quick Look のパネル（QLPreviewPanel）。10.6 以降は公開 API、10.5 は非公開の
// 古い API、Tiger には無い（自作の Tiger QuickLook に任せる）。
// 10.4 SDK でもコンパイルできるよう、クラスは実行時に探してメソッドは自前で宣言する。

@interface NSObject (AFQuickLookPanelMethods)
+ (id)sharedPreviewPanel;
+ (BOOL)sharedPreviewPanelExists;
- (void)setURLs:(NSArray *)urls currentIndex:(NSUInteger)index preservingDisplayState:(BOOL)preserve;
@end

static Class AFQuickLookPanelClass(void)
{
    static BOOL searched = NO;
    static Class panelClass = Nil;
    if (!searched) {
        searched = YES;
        panelClass = NSClassFromString(@"QLPreviewPanel");
        NSArray *candidates = [NSArray arrayWithObjects:
            @"/System/Library/Frameworks/QuickLookUI.framework",                       // macOS 11 以降
            @"/System/Library/Frameworks/Quartz.framework/Frameworks/QuickLookUI.framework", // 10.6〜
            @"/System/Library/PrivateFrameworks/QuickLookUI.framework",                // 10.5
            nil];
        NSEnumerator *e = [candidates objectEnumerator];
        NSString *path;
        while (panelClass == Nil && (path = [e nextObject]) != nil) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
                [[NSBundle bundleWithPath:path] load];
                panelClass = NSClassFromString(@"QLPreviewPanel");
            }
        }
    }
    return panelClass;
}

// 10.6 以降の公開 API（データソースで項目を渡す）が使えるか
static BOOL AFHasModernQuickLook(void)
{
    Class panelClass = AFQuickLookPanelClass();
    return panelClass != Nil && [panelClass respondsToSelector:@selector(sharedPreviewPanelExists)];
}

// 開いている Quick Look パネル（無ければ nil。パネルを作らずに調べる）
static id AFVisibleModernQuickLookPanel(void)
{
    if (!AFHasModernQuickLook()) return nil;
    Class panelClass = AFQuickLookPanelClass();
    if (![panelClass sharedPreviewPanelExists]) return nil;
    id panel = [panelClass sharedPreviewPanel];
    return [panel isVisible] ? panel : nil;
}

// 行のラベルの形（左右が丸い）。NSBezierPath の角丸は 10.5 からなので自前で
static NSBezierPath *AFRowLabelPath(NSRect rect)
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

@interface NSObject (AFListLabels)
- (int)labelForRow:(NSInteger)row;
@end

// ---------------------------------------------------------------------------
// ⌘↓ で「開く」ためのリスト表示。メニューの「開く」は ⌘O が使っているので、
// キー入力を直接見て判定する。

@interface AFListTableView : NSTableView
@end

@implementation AFListTableView

// 右クリック: その行を選んでから（選んでいなければ）メニューを出す。行のないところなら選択解除
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    [[self window] makeFirstResponder:self];
    NSInteger row = [self rowAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (row < 0) {
        [self deselectAll:nil];
    } else if (![self isRowSelected:row]) {
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    }
    return [(id)[self delegate] contextMenuForView:self];
}

// ラベルの色: 選んでいない行の後ろを、ラベルの色の角丸で塗る（Snow Leopard と同じ）
- (void)drawRow:(NSInteger)row clipRect:(NSRect)clipRect
{
    if (![self isRowSelected:row] && [[self dataSource] respondsToSelector:@selector(labelForRow:)]) {
        NSColor *color = AFLabelColor([(id)[self dataSource] labelForRow:row]);
        if (color != nil) {
            NSRect rect = NSInsetRect([self rectOfRow:row], 2, 1);
            [color set];
            [AFRowLabelPath(rect) fill];
        }
    }
    [super drawRow:row clipRect:clipRect];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] == 1) {
        unichar c = [chars characterAtIndex:0];
        NSUInteger mods = [event modifierFlags]
            & (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask | NSShiftKeyMask);
        if (c == NSDownArrowFunctionKey && mods == NSCommandKeyMask) {
            [NSApp sendAction:@selector(openSelection:) to:nil from:self];
            return;
        }
        if (c == ' ' && mods == 0) {
            // スペースで Quick Look
            [NSApp sendAction:@selector(toggleQuickLook:) to:nil from:self];
            return;
        }
        if ((c == '\r' || c == 3) && mods == 0) {
            // Return で名称変更（Finder と同じ）
            [NSApp sendAction:@selector(renameSelection:) to:nil from:self];
            return;
        }
    }
    [super keyDown:event];
}

@end

// ---------------------------------------------------------------------------

@interface AFBrowserWindowController (Private)
- (void)buildToolbar;
- (void)buildContent;
- (void)showPath:(NSString *)path pushHistory:(BOOL)push;
- (void)reloadCurrentFolder;
- (void)updateStatus;
- (void)updateNavigationControl;
- (NSArray *)selectedEntries;
- (void)setViewMode:(int)mode;
- (void)applySort;
- (void)updateSortIndicator;
- (void)updateTitleForPath:(NSString *)path;
- (void)applyViewOptions;
- (void)springOpen;
- (void)updateInspector;
- (void)springRestore;
- (void)quickLookSelectionChanged;
- (void)showBuiltInPreview;
- (NSString *)targetFolder;
- (void)copyFinished:(NSDictionary *)result;
- (NSRect)mainViewFrame;
- (void)updateSearchMinSize;
@end

// ---------------------------------------------------------------------------
// タイトルを ⌘-クリックすると、上の階層のフォルダのメニューを出すウインドウ。
// Tiger 標準のメニューは選ぶと純正 Finder で開いてしまい、NAS では出ないので自前で出す。

@interface NSObject (AFTitlePathMenu)
- (NSMenu *)titlePathMenu;
@end

@interface AFBrowserWindow : NSWindow
@end

@implementation AFBrowserWindow

// タイトルの文字（と左のアイコン）が描かれているあたりか
- (BOOL)isPointOnTitle:(NSPoint)point
{
    NSRect frame = [self frame];
    if (point.y < NSHeight(frame) - 22.0 || point.y > NSHeight(frame)) return NO;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSFont titleBarFontOfSize:0]
                                                      forKey:NSFontAttributeName];
    CGFloat half = [[self title] sizeWithAttributes:attrs].width / 2.0 + 24.0;  // アイコンの分も
    return fabs(point.x - NSWidth(frame) / 2.0) <= half;
}

- (void)sendEvent:(NSEvent *)event
{
    if ([event type] == NSLeftMouseDown && ([event modifierFlags] & NSCommandKeyMask)
        && [self isPointOnTitle:[event locationInWindow]]) {
        NSMenu *menu = [(id)[self delegate] titlePathMenu];
        if (menu != nil) {
            NSRect frame = [self frame];
            if ([menu respondsToSelector:@selector(popUpMenuPositioningItem:atLocation:inView:)]) {
                // 10.6 以降: 一番上の項目がタイトルの位置に重なるように出す
                NSPoint location = NSMakePoint(NSMidX(frame) - 30.0, NSMaxY(frame) - 2.0);
                [menu popUpMenuPositioningItem:[menu itemAtIndex:0] atLocation:location inView:nil];
            } else {
                [NSMenu popUpContextMenu:menu withEvent:event forView:[self contentView]];
            }
            return;
        }
    }
    [super sendEvent:event];
}

@end

@implementation AFBrowserWindowController

- (id)initWithPath:(NSString *)path
{
    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask
                     | NSResizableWindowMask | NSUnifiedTitleAndToolbarWindowMask;
    NSWindow *window = [[AFBrowserWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 460)
                                                   styleMask:style
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setMinSize:NSMakeSize(480, 260)];
    [window setReleasedWhenClosed:NO];
    // 10.10 以降はタイトルとツールバーの部分が白っぽいので、Snow Leopard に近いグレーにする
    // （タイトルバーを透明にして、ウインドウの背景色を見せる。下のステータスバーも同じ色になる）。
    // Tiger〜10.6 はもともと灰色のグラデーションなので何もしない
    if ([window respondsToSelector:@selector(setTitlebarAppearsTransparent:)]) {
        [window setTitlebarAppearsTransparent:YES];
        [window setBackgroundColor:[NSColor colorWithCalibratedWhite:0.80 alpha:1.0]];
    }

    self = [super initWithWindow:window];
    [window release];
    if (self) {
        history = [[NSMutableArray alloc] init];
        historyIndex = -1;
        entries = [[NSArray alloc] init];

        [window setDelegate:(id)self];
        // どこかでファイル操作があったら、そのフォルダを表示していれば読み直す
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(folderContentsChanged:)
                                                     name:AFFolderContentsChangedNotification object:nil];
        // 表示中のボリュームが取り出されたら、ホームへ移る
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(labelsChanged:)
                                                     name:AFLabelsChangedNotification object:nil];
        [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(volumeDidUnmount:)
                                                                   name:NSWorkspaceDidUnmountNotification object:nil];
        viewMode = AFViewModeList;
        // 前回の並べ方（アイコン表示の整頓順序・リスト表示の列の見出し）
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *savedKey = [defaults stringForKey:kSortKeyDefaultsKey];
        NSArray *keys = [NSArray arrayWithObjects:@"name", @"date", @"created", @"size", @"kind", @"label", nil];
        sortKey = [([keys containsObject:savedKey] ? savedKey : @"name") copy];
        sortAscending = [defaults objectForKey:kSortAscendingDefaultsKey] != nil
            ? [defaults boolForKey:kSortAscendingDefaultsKey] : YES;
        [self buildToolbar];
        [self buildContent];
        [window center];
        // Quick Look のパネルはレスポンダチェーンをたどって相手を探すので、
        // ウインドウの次にこのコントローラが来るようにしておく
        if ([window nextResponder] == nil) {
            [window setNextResponder:self];
        }

        [self showPath:path pushHistory:YES];

        // 前回選んでいた表示モードで開く
        NSNumber *saved = [[NSUserDefaults standardUserDefaults] objectForKey:kViewModeDefaultsKey];
        [self setViewMode:(saved != nil ? [saved intValue] : AFViewModeList)];
    }
    return self;
}

- (void)dealloc
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(springRestore) object:nil];
    [springTimer invalidate];
    [springTimer release];
    [springWatchTimer invalidate];
    [springWatchTimer release];
    [springTarget release];
    [springOrigin release];
    [springOriginRoot release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [pendingSelectPath release];
    [quickLookURLs release];
    [watchedPath release];
    [displayedPath release];
    [iconRequest cancel];
    [iconRequest release];
    [iconView setDelegate:nil];
    [sidebar setDelegate:nil];
    [listView setDataSource:nil];
    [listView setDelegate:nil];
    [currentPath release];
    [sortKey release];
    [history release];
    [entries release];
    [sidebar release];
    [splitView release];
    [listView release];
    [statusField release];
    [iconSizeSlider release];
    [navigationControl release];
    [viewModeControl release];
    [contentContainer release];
    [listScrollView release];
    [iconScrollView release];
    [iconView release];
    [columnView setDelegate:nil];
    [columnView release];
    [searchOperation cancel];
    [searchOperation release];
    [searchField release];
    [scopeBar release];
    [scopeControl release];
    [searchKindControl release];
    [searchSpinner release];
    [searchKindPopup release];
    [searchDatePopup release];
    [searchFolder release];
    [super dealloc];
}

- (NSString *)currentPath
{
    return currentPath;
}

// ---------------------------------------------------------------------------
// 画面の組み立て（Auto Layout は 10.7 からなので、frame と autoresizingMask で組む）

- (void)buildToolbar
{
    navigationControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 0, 64, 25)];
    [navigationControl setSegmentCount:2];
    // gcc 4.0 は @"" の中の記号を正しく扱えないので、文字コードから作る
    unichar left = 0x25C0, right = 0x25B6;   // ◀ ▶
    [navigationControl setLabel:[NSString stringWithCharacters:&left length:1] forSegment:0];
    [navigationControl setLabel:[NSString stringWithCharacters:&right length:1] forSegment:1];
    [navigationControl setWidth:28 forSegment:0];
    [navigationControl setWidth:28 forSegment:1];
    [[navigationControl cell] setTrackingMode:NSSegmentSwitchTrackingMomentary];
    [navigationControl setTarget:self];
    [navigationControl setAction:@selector(navigationClicked:)];

    // 表示切り替え（アイコン／リスト／カラム）
    viewModeControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 0, 200, 25)];
    [viewModeControl setSegmentCount:3];
    [viewModeControl setLabel:AFLocalized(@"Icon") forSegment:AFViewModeIcon];
    [viewModeControl setLabel:AFLocalized(@"List") forSegment:AFViewModeList];
    [viewModeControl setLabel:AFLocalized(@"Column") forSegment:AFViewModeColumn];
    [viewModeControl sizeToFit];
    // Tiger では sizeToFit の高さが足りず上が切れるので、戻る／進むと同じ高さにそろえる
    NSRect modeFrame = [viewModeControl frame];
    modeFrame.size.height = 25;
    [viewModeControl setFrame:modeFrame];
    [viewModeControl setTarget:self];
    [viewModeControl setAction:@selector(viewModeClicked:)];

    [self buildSearchUI];   // 右端の検索欄（AFBrowserWindowController+Search.m）

    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"AFBrowserToolbar"];
    [toolbar setDelegate:(id)self];
    [toolbar setAllowsUserCustomization:NO];
    [toolbar setDisplayMode:NSToolbarDisplayModeIconOnly];
    [[self window] setToolbar:toolbar];
    [toolbar release];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier
 willBeInsertedIntoToolbar:(BOOL)flag
{
    if ([identifier isEqualToString:kNavigationItemID]) {
        NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
        [item setLabel:AFLocalized(@"Back/Forward")];
        [item setView:navigationControl];
        NSSize size = [navigationControl frame].size;
        [item setMinSize:size];
        [item setMaxSize:size];
        return item;
    }
    if ([identifier isEqualToString:kViewModeItemID]) {
        NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
        [item setLabel:AFLocalized(@"View")];
        [item setView:viewModeControl];
        NSSize size = [viewModeControl frame].size;
        [item setMinSize:size];
        [item setMaxSize:size];
        return item;
    }
    if ([identifier isEqualToString:kSearchItemID]) {
        NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
        [item setLabel:AFLocalized(@"Search")];
        [item setView:searchField];
        [item setMinSize:NSMakeSize(120, NSHeight([searchField frame]))];
        [item setMaxSize:NSMakeSize(200, NSHeight([searchField frame]))];
        return item;
    }
    return nil;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
    return [NSArray arrayWithObjects:kNavigationItemID, NSToolbarFlexibleSpaceItemIdentifier,
                                     kViewModeItemID, kSearchItemID, nil];
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (void)buildContent
{
    NSView *content = [[self window] contentView];
    NSRect bounds = [content bounds];

    // 下端のステータスバー（「17 項目、311.53 GB 空き」）
    statusField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 3, bounds.size.width, 16)];
    [statusField setEditable:NO];
    [statusField setSelectable:NO];
    [statusField setBordered:NO];
    [statusField setDrawsBackground:NO];
    [statusField setAlignment:NSCenterTextAlignment];
    [statusField setFont:[NSFont systemFontOfSize:11.0]];
    [statusField setTextColor:[NSColor colorWithCalibratedWhite:0.25 alpha:1.0]];
    [statusField setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];
    [[statusField cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    [content addSubview:statusField];

    // アイコンのサイズのスライダー（右下。アイコン表示のときだけ出す）
    iconSizeSlider = [[NSSlider alloc] initWithFrame:NSMakeRect(bounds.size.width - 130, 2, 100, 17)];
    [[iconSizeSlider cell] setControlSize:NSSmallControlSize];
    [iconSizeSlider setMinValue:16];
    [iconSizeSlider setMaxValue:128];
    [iconSizeSlider setContinuous:YES];
    [iconSizeSlider setTarget:self];
    [iconSizeSlider setAction:@selector(iconSizeChanged:)];
    [iconSizeSlider setToolTip:AFLocalized(@"Icon size")];
    [iconSizeSlider setAutoresizingMask:(NSViewMinXMargin | NSViewMaxYMargin)];
    [iconSizeSlider setHidden:YES];
    [content addSubview:iconSizeSlider];

    NSRect splitFrame = NSMakeRect(0, kStatusBarHeight, bounds.size.width, bounds.size.height - kStatusBarHeight);
    splitView = [[NSSplitView alloc] initWithFrame:splitFrame];
    [splitView setVertical:YES];
    [splitView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [splitView setDelegate:(id)self];

    // 左: サイドバー
    sidebar = [[AFSidebarController alloc] initWithFrame:NSMakeRect(0, 0, kSidebarWidth, splitFrame.size.height)];
    [sidebar setDelegate:self];
    [splitView addSubview:[sidebar view]];

    // 右: 表示モードごとに中身を入れ替える入れ物
    CGFloat listX = kSidebarWidth + [splitView dividerThickness];
    NSRect containerFrame = NSMakeRect(listX, 0, splitFrame.size.width - listX, splitFrame.size.height);
    contentContainer = [[NSView alloc] initWithFrame:containerFrame];
    [contentContainer setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    // リスト表示
    NSScrollView *listScroll = [[NSScrollView alloc] initWithFrame:
        NSMakeRect(0, 0, containerFrame.size.width, containerFrame.size.height)];
    [listScroll setHasVerticalScroller:YES];
    [listScroll setHasHorizontalScroller:YES];
    [listScroll setAutohidesScrollers:YES];
    [listScroll setBorderType:NSNoBorder];
    [listScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    NSSize listSize = [listScroll contentSize];
    listView = [[AFListTableView alloc] initWithFrame:NSMakeRect(0, 0, listSize.width, listSize.height)];
    // 純正 Finder のように、一覧のまわりに青いフォーカスの枠を出さない
    [listView setFocusRingType:NSFocusRingTypeNone];

    NSArray *columns = [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"name", AFLocalized(@"Name"), [NSNumber numberWithFloat:280], nil],
        [NSArray arrayWithObjects:@"date", AFLocalized(@"Date Modified"), [NSNumber numberWithFloat:150], nil],
        [NSArray arrayWithObjects:@"size", AFLocalized(@"Size"), [NSNumber numberWithFloat:80], nil],
        [NSArray arrayWithObjects:@"kind", AFLocalized(@"Kind"), [NSNumber numberWithFloat:140], nil],
        nil];
    NSEnumerator *e = [columns objectEnumerator];
    NSArray *spec;
    while ((spec = [e nextObject]) != nil) {
        NSString *identifier = [spec objectAtIndex:0];
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:identifier];
        [[column headerCell] setStringValue:[spec objectAtIndex:1]];
        [column setWidth:[[spec objectAtIndex:2] floatValue]];
        [column setMinWidth:40];
        [column setEditable:[identifier isEqualToString:@"name"]];
        if ([identifier isEqualToString:@"name"]) {
            AFIconTextCell *cell = [[AFIconTextCell alloc] initTextCell:@""];
            [cell setLineBreakMode:NSLineBreakByTruncatingMiddle];
            [column setDataCell:cell];
            [cell release];
        } else {
            [[column dataCell] setLineBreakMode:NSLineBreakByTruncatingTail];
            if ([identifier isEqualToString:@"size"]) {
                [[column dataCell] setAlignment:NSRightTextAlignment];
            }
        }
        [[column dataCell] setFont:[NSFont systemFontOfSize:12.0]];
        [listView addTableColumn:column];
        [column release];
    }

    [listView setRowHeight:18.0];
    [listView setUsesAlternatingRowBackgroundColors:YES];
    [listView setAllowsMultipleSelection:YES];
    // ウインドウの幅が変わったら「名前」の列で吸収する（Snow Leopard と同じ）
    [listView setColumnAutoresizingStyle:NSTableViewFirstColumnOnlyAutoresizingStyle];
    // 最初から表示幅に収まるよう、他の列の残りを「名前」の列に割り当てる
    CGFloat othersWidth = 0;
    NSEnumerator *ce = [[listView tableColumns] objectEnumerator];
    NSTableColumn *col;
    while ((col = [ce nextObject]) != nil) {
        if (![[col identifier] isEqualToString:@"name"]) {
            othersWidth += [col width] + [listView intercellSpacing].width;
        }
    }
    CGFloat nameWidth = listSize.width - othersWidth - [listView intercellSpacing].width;
    [[listView tableColumnWithIdentifier:@"name"] setWidth:(nameWidth > 120 ? nameWidth : 120)];
    [listView setDataSource:(id)self];
    [listView setDelegate:(id)self];
    [listView setTarget:self];
    [listView setDoubleAction:@selector(openSelection:)];
    // ドラッグ＆ドロップ: 行をドラッグして他のフォルダ・他のアプリへ、ファイルを行（フォルダ）や余白へ
    [listView registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    [listView setDraggingSourceOperationMask:AFDragSourceOperations forLocal:YES];
    [listView setDraggingSourceOperationMask:AFDragSourceOperations forLocal:NO];
    [self updateSortIndicator];
    [listScroll setDocumentView:listView];

    listScrollView = listScroll;   // init で作った分の参照をそのまま持つ

    // アイコン表示
    iconScrollView = [[NSScrollView alloc] initWithFrame:[listScroll frame]];
    [iconScrollView setHasVerticalScroller:YES];
    [iconScrollView setAutohidesScrollers:YES];
    [iconScrollView setBorderType:NSNoBorder];
    [iconScrollView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    iconView = [[AFIconView alloc] initWithFrame:NSMakeRect(0, 0, [iconScrollView contentSize].width,
                                                            [iconScrollView contentSize].height)];
    [iconView setAutoresizingMask:NSViewWidthSizable];
    [iconView setFocusRingType:NSFocusRingTypeNone];
    [iconView setDelegate:self];
    [iconScrollView setDocumentView:iconView];
    [contentContainer addSubview:listScrollView];
    [splitView addSubview:contentContainer];
    [content addSubview:splitView];

    [[self window] setInitialFirstResponder:listView];

    // 表示オプション（文字やアイコンの大きさ）。どのウインドウで変えても全部に反映する
    [self applyViewOptions];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(viewOptionsChanged:)
                                                 name:AFViewOptionsChangedNotification object:nil];
}

- (void)viewOptionsChanged:(NSNotification *)note
{
    [self applyViewOptions];
}

- (void)applyViewOptions
{
    // アイコン表示
    CGFloat size = AFIconViewIconSize();
    BOOL iconSizeChanged = (size != [iconView iconSize]);
    [iconView setIconSize:size];
    [iconView setTextSize:AFIconViewTextSize()];
    [iconSizeSlider setFloatValue:size];
    if (iconSizeChanged) {
        // 64 を超えたら、本物のアイコンを細かく作り直す（足りているものは何もしない）
        AFSetRequiredIconPoints((int)size);
        if ([entries count] > 0) {
            [iconRequest cancel];
            [iconRequest release];
            iconRequest = [AFLoadIconsInBackground(entries, self, @selector(iconsLoaded:)) retain];
        }
    }

    // リスト表示
    NSFont *font = [NSFont systemFontOfSize:AFListTextSize()];
    CGFloat listIconSize = AFListIconSize();
    NSEnumerator *e = [[listView tableColumns] objectEnumerator];
    NSTableColumn *column;
    while ((column = [e nextObject]) != nil) {
        [[column dataCell] setFont:font];
    }
    [(AFIconTextCell *)[[listView tableColumnWithIdentifier:@"name"] dataCell] setIconSize:listIconSize];
    CGFloat textHeight = AFLineHeightForFont(font) + 1;
    [listView setRowHeight:(textHeight > listIconSize + 2 ? textHeight : listIconSize + 2)];
    [listView setNeedsDisplay:YES];

    // カラム表示
    [columnView setTextSize:AFColumnTextSize() showsIcons:AFColumnShowsIcons()];
}

- (int)viewMode
{
    return viewMode;
}

- (IBAction)toggleViewOptions:(id)sender
{
    [[AFViewOptionsPanel sharedPanel] toggle];
}

// ウインドウの大きさを変えても、サイドバーの幅は変えずにリスト側だけ伸び縮みさせる
- (void)splitView:(NSSplitView *)sender resizeSubviewsWithOldSize:(NSSize)oldSize
{
    NSArray *subviews = [sender subviews];
    if ([subviews count] < 2) {
        [sender adjustSubviews];
        return;
    }
    NSView *left = [subviews objectAtIndex:0];
    NSView *right = [subviews objectAtIndex:1];
    NSRect bounds = [sender bounds];
    CGFloat divider = [sender dividerThickness];

    CGFloat leftWidth = [left frame].size.width;
    CGFloat maxLeft = bounds.size.width - divider - 150.0;
    if (leftWidth > maxLeft) leftWidth = maxLeft;
    if (leftWidth < 0) leftWidth = 0;

    [left setFrame:NSMakeRect(0, 0, leftWidth, bounds.size.height)];
    [right setFrame:NSMakeRect(leftWidth + divider, 0,
                               bounds.size.width - leftWidth - divider, bounds.size.height)];
}

// サイドバーの幅を変えたら、検索中のウインドウの最小の幅も合わせる
- (void)splitViewDidResizeSubviews:(NSNotification *)note
{
    if (searching) [self updateSearchMinSize];
}

- (CGFloat)splitView:(NSSplitView *)sender constrainMinCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
    return 120.0;
}

- (CGFloat)splitView:(NSSplitView *)sender constrainMaxCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
    return [self maxSidebarWidthForSplitWidth:NSWidth([sender frame]) divider:[sender dividerThickness]];
}

// ---------------------------------------------------------------------------
// フォルダの移動と読み込み

- (void)showPath:(NSString *)path pushHistory:(BOOL)push
{
    if (path == nil) return;
    [AFInlineNameEditor finishEditing];
    path = [path stringByStandardizingPath];
    // 検索結果からフォルダを開いたとき・サイドバーで移ったときは、検索を終えて元の表示に戻す
    if (searching) [self endSearch];

    if (push) {
        BOOL sameAsCurrent = historyIndex >= 0 && [[history objectAtIndex:historyIndex] isEqualToString:path];
        if (!sameAsCurrent) {
            // 戻ったあとに別の場所へ移動したら、その先の「進む」履歴は捨てる
            while ((int)[history count] > historyIndex + 1) {
                [history removeLastObject];
            }
            [history addObject:path];
            historyIndex = (int)[history count] - 1;
        }
    }

    [currentPath release];
    currentPath = [path copy];
    [self updateTitleForPath:path];

    [sidebar highlightPath:path];
    [self updateNavigationControl];
    if (viewMode == AFViewModeColumn) {
        [columnView setRootPath:path];
    }

    // 読み込みはふつう一瞬で終わるので、前のフォルダの中身はすぐには消さず、
    // 新しい中身が届いたら入れ替える（毎回いったん真っ白になるとちらついて重く見える）。
    // NAS などで時間がかかるときだけ、少し待ってから空にする。
    [self reloadCurrentFolder];
    [self performSelector:@selector(clearIfStillLoading:)
               withObject:[NSNumber numberWithInt:loadGeneration] afterDelay:0.25];
}

- (void)clearIfStillLoading:(NSNumber *)generation
{
    if (!loading || windowClosed || [generation intValue] != loadGeneration) return;
    [iconRequest cancel];
    [entries release];
    entries = [[NSArray alloc] init];
    [listView deselectAll:nil];
    [listView reloadData];
    [iconView setEntries:entries];
}

- (void)iconsLoaded:(AFIconLoadRequest *)request
{
    if (request != iconRequest) return;
    [listView setNeedsDisplay:YES];
    [iconView setNeedsDisplay:YES];
}

// ウインドウのタイトル。NAS 上のフォルダはディスクに触らない名前で済ませる
- (void)updateTitleForPath:(NSString *)path
{
    NSWindow *window = [self window];
    if ([path hasPrefix:@"/Volumes/"]) {
        // NAS のマウント先そのものなら、本当の共有名（DISK1_PT1 など）を出す
        NSString *volumeName = AFVolumeDisplayName(path);
        [window setRepresentedFilename:@""];
        [window setTitle:(volumeName != nil ? volumeName : [path lastPathComponent])];
    } else {
        [window setRepresentedFilename:path];   // タイトルの左にフォルダのアイコンが付く
        [window setTitle:[[NSFileManager defaultManager] displayNameAtPath:path]];
    }
}

- (void)reloadCurrentFolder
{
    loading = YES;
    loadGeneration++;
    [self updateStatus];
    [AFDirectoryLoader loadPath:currentPath generation:loadGeneration
                         target:self selector:@selector(listingLoaded:)];
}

- (void)listingLoaded:(AFDirectoryListing *)listing
{
    if (windowClosed || [listing generation] != loadGeneration) {
        return; // ウインドウが閉じられたか、もっと新しい読み込みがある
    }
    loading = NO;
    if (searching) return;   // 検索中は、一覧に検索結果を出している

    // 読み直しでも、選んでいた項目の選択は残す
    NSMutableSet *selectedPaths = [NSMutableSet set];
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        [selectedPaths addObject:[entry path]];
    }

    // 同じフォルダの読み直し（変化の知らせなど）なら、アイコン表示のスクロール位置を保つ
    BOOL sameFolder = (displayedPath != nil && [displayedPath isEqualToString:[listing path]]);
    NSPoint iconScroll = [[iconScrollView contentView] bounds].origin;
    [displayedPath release];
    displayedPath = [[listing path] copy];

    // ローカルのフォルダは変化を監視する（NAS は前に来たときに読み直す）
    currentIsNetwork = [listing onNetworkVolume];
    NSString *watchTarget = ([listing succeeded] && !currentIsNetwork) ? [listing path] : nil;
    if (!(watchTarget == nil && watchedPath == nil) && ![watchTarget isEqualToString:watchedPath]) {
        [[AFFolderWatcher sharedWatcher] unwatchPath:watchedPath];
        [watchedPath release];
        watchedPath = [watchTarget copy];
        [[AFFolderWatcher sharedWatcher] watchPath:watchedPath];
    }

    [entries release];
    entries = [AFSortEntries(AFEntriesWithLocalizedNames([listing entries], [listing path]),
                             sortKey, sortAscending) retain];
    freeBytes = [listing freeBytes];
    [listView reloadData];
    // 本物のアイコンは裏で作って、届いたものから差し替える
    [iconRequest cancel];
    [iconRequest release];
    iconRequest = [AFLoadIconsInBackground(entries, self, @selector(iconsLoaded:)) retain];

    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    NSUInteger count = [entries count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        if ([selectedPaths containsObject:[[entries objectAtIndex:i] path]]) {
            [rows addIndex:i];
        }
    }
    [listView selectRowIndexes:rows byExtendingSelection:NO];
    [iconView setEntries:entries];
    if (sameFolder) [iconView scrollPoint:iconScroll];
    [iconView selectEntriesWithPaths:selectedPaths];

    // 新規フォルダや名称変更のあと: その項目を選んで見える位置へ
    if (pendingSelectPath != nil) {
        NSUInteger count2 = [entries count];
        NSUInteger j;
        for (j = 0; j < count2; j++) {
            if ([[[entries objectAtIndex:j] path] isEqualToString:pendingSelectPath]) {
                [listView selectRowIndexes:[NSIndexSet indexSetWithIndex:j] byExtendingSelection:NO];
                [listView scrollRowToVisible:j];
                [iconView selectEntriesWithPaths:[NSSet setWithObject:pendingSelectPath]];
                if (pendingRename) {
                    [self performSelector:@selector(renameSelection:) withObject:nil afterDelay:0];
                }
                break;
            }
        }
        [pendingSelectPath release];
        pendingSelectPath = nil;
        pendingRename = NO;
    }

    if (![listing succeeded]) {
        [statusField setStringValue:AFLocalized(@"The folder can't be opened.")];
        return;
    }
    [self updateStatus];
}

- (void)updateStatus
{
    if (searching) {
        [self updateSearchStatus];
        return;
    }
    if (loading) {
        [statusField setStringValue:AFLocalized(@"Loading...")];
        return;
    }
    NSUInteger count = [entries count];
    unsigned long long free = freeBytes;
    if (viewMode == AFViewModeColumn && columnView != nil) {
        count = [columnView deepestFolderItemCount];
        free = [columnView deepestFolderFreeBytes];
    }
    NSString *format = (count == 1) ? AFLocalized(@"%d item, %@ available") : AFLocalized(@"%d items, %@ available");
    [statusField setStringValue:[NSString stringWithFormat:format, (int)count, AFFormatByteCount(free)]];
}

- (void)updateNavigationControl
{
    [navigationControl setEnabled:(historyIndex > 0) forSegment:0];
    [navigationControl setEnabled:(historyIndex < (int)[history count] - 1) forSegment:1];
}

- (void)sidebar:(AFSidebarController *)aSidebar didSelectPath:(NSString *)path
{
    [self showPath:path pushHistory:YES];
}

// ローカルのフォルダは kqueue で監視しているので、変化があれば知らせが来る。
// NAS は監視できない（他のMacでの変更は届かない）ので、ウインドウが前に来たら読み直す。
- (void)windowDidResize:(NSNotification *)note
{
    [self checkToolbarOverflow];
}

- (void)windowDidBecomeMain:(NSNotification *)note
{
    [self updateInspector];
    if (currentIsNetwork && currentPath != nil && !loading && !searching && viewMode != AFViewModeColumn) {
        [self reloadCurrentFolder];
    }
}

// 取り消しの記録はアプリで1つ（どのウインドウで ⌘Z を押しても、最後の操作から戻る）
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window
{
    return [AFFileOperations undoManager];
}

- (void)windowWillClose:(NSNotification *)note
{
    windowClosed = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[AFFolderWatcher sharedWatcher] unwatchPath:watchedPath];
    [watchedPath release];
    watchedPath = nil;
    [iconRequest cancel];
    [searchOperation cancel];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AFFolderContentsChangedNotification object:nil];
    if ([[AFPreviewController sharedController] owner] == self) {
        [[AFPreviewController sharedController] close];
    }
    // このウインドウの Quick Look を出していたら閉じる
    id panel = AFVisibleModernQuickLookPanel();
    if (panel != nil && (id)[panel dataSource] == (id)self) {
        [panel orderOut:nil];
        [panel setDataSource:nil];
        [panel setDelegate:nil];
    }
    [columnView invalidate];
}

- (void)columnViewDidChange:(AFColumnViewController *)aColumnView
{
    // タイトルは一番右の列のフォルダ（Finder のカラム表示と同じ）
    NSString *folder = [columnView deepestFolderPath];
    if (folder != nil) [self updateTitleForPath:folder];
    [self updateStatus];
    [self quickLookSelectionChanged];
}

// ---------------------------------------------------------------------------
// 表示モード

// 一覧（リスト・アイコン）を置く場所。検索中は上の帯の分を空ける
- (NSRect)mainViewFrame
{
    NSRect frame = [contentContainer bounds];
    if (searching && [scopeBar superview] == contentContainer) {
        frame.size.height -= NSHeight([scopeBar frame]);
    }
    return frame;
}

- (void)setViewMode:(int)mode
{
    [AFInlineNameEditor finishEditing];
    if (mode != AFViewModeIcon && mode != AFViewModeList && mode != AFViewModeColumn) {
        mode = AFViewModeList;
    }
    // 検索結果はカラム表示では出せない（Snow Leopard と同じ）
    if (searching && mode == AFViewModeColumn) {
        [viewModeControl setSelectedSegment:viewMode];
        return;
    }
    // カラム表示から切り替えるときは、カラムで開いていた一番右のフォルダを表示する
    // （そうしないと、カラム表示を始めたときのフォルダに戻ってしまう）
    BOOL navigated = NO;
    if (viewMode == AFViewModeColumn && mode != AFViewModeColumn && columnView != nil) {
        NSString *deepest = [columnView deepestFolderPath];
        viewMode = mode;
        if (deepest != nil && ![deepest isEqualToString:currentPath]) {
            [self showPath:deepest pushHistory:YES];   // ここで読み込みも始まる
            navigated = YES;
        }
    }
    viewMode = mode;
    [viewModeControl setSelectedSegment:mode];
    [[NSUserDefaults standardUserDefaults] setObject:[NSNumber numberWithInt:mode] forKey:kViewModeDefaultsKey];

    NSView *newView;
    NSView *responder;
    if (mode == AFViewModeColumn) {
        if (columnView == nil) {
            columnView = [[AFColumnViewController alloc] initWithFrame:[contentContainer bounds]];
            [columnView setDelegate:self];
            [columnView setTextSize:AFColumnTextSize() showsIcons:AFColumnShowsIcons()];
        }
        [[columnView view] setFrame:[contentContainer bounds]];
        [columnView setRootPath:currentPath];
        newView = [columnView view];
        responder = newView;
    } else if (mode == AFViewModeIcon) {
        [iconScrollView setFrame:[self mainViewFrame]];
        newView = iconScrollView;
        responder = iconView;
        if (!navigated && !searching) [self reloadCurrentFolder];
    } else {
        [listScrollView setFrame:[self mainViewFrame]];
        newView = listScrollView;
        responder = listView;
        if (!navigated && !searching) [self reloadCurrentFolder];
    }

    // 入れ物の中身を入れ替える
    NSArray *old = [[[contentContainer subviews] copy] autorelease];
    NSEnumerator *e = [old objectEnumerator];
    NSView *view;
    while ((view = [e nextObject]) != nil) {
        if (view != newView && view != scopeBar) [view removeFromSuperview];
    }
    if ([newView superview] != contentContainer) {
        [contentContainer addSubview:newView];
    }
    [iconSizeSlider setHidden:(mode != AFViewModeIcon)];
    [[self window] makeFirstResponder:responder];
    [self updateStatus];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFViewModeDidChangeNotification object:self];
}

- (void)iconSizeChanged:(id)sender
{
    // 8 ポイント刻み。保存すると全ウインドウと表示オプションのパネルに反映される
    CGFloat size = floor([iconSizeSlider floatValue] / 8.0 + 0.5) * 8.0;
    if (size < 16) size = 16;
    if (size == AFIconViewIconSize()) return;
    AFSetViewOption(AFIconSizeKey, [NSNumber numberWithFloat:size]);
}

- (void)viewModeClicked:(id)sender
{
    [self setViewMode:(int)[viewModeControl selectedSegment]];
}

- (IBAction)selectViewMode:(id)sender
{
    [self setViewMode:(int)[sender tag]];
}

// ---------------------------------------------------------------------------
// アクション

- (void)navigationClicked:(id)sender
{
    if ([navigationControl selectedSegment] == 0) {
        [self goBack:sender];
    } else {
        [self goForward:sender];
    }
}

- (IBAction)goBack:(id)sender
{
    if (historyIndex > 0) {
        historyIndex--;
        [self showPath:[history objectAtIndex:historyIndex] pushHistory:NO];
    }
}

- (IBAction)goForward:(id)sender
{
    if (historyIndex < (int)[history count] - 1) {
        historyIndex++;
        [self showPath:[history objectAtIndex:historyIndex] pushHistory:NO];
    }
}

- (IBAction)goToEnclosingFolder:(id)sender
{
    if (![currentPath isEqualToString:@"/"]) {
        [self showPath:[currentPath stringByDeletingLastPathComponent] pushHistory:YES];
    }
}

// タイトルの ⌘-クリックで出す、今のフォルダから上の階層の一覧（ボリュームの一番上まで）
- (NSMenu *)titlePathMenu
{
    // カラム表示ではタイトルに出ている一番深いフォルダから
    NSString *start = [self targetFolder];
    if (start == nil) return nil;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSImage *folderIcon = [ws iconForFileType:NSFileTypeForHFSTypeCode('fldr')];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];

    NSString *path = start;
    while (path != nil) {
        NSArray *parts = [path pathComponents];
        BOOL underVolumes = [parts count] >= 3 && [[parts objectAtIndex:1] isEqualToString:@"Volumes"];
        BOOL isVolumeRoot = [path isEqualToString:@"/"] || (underVolumes && [parts count] == 3);
        NSString *root = underVolumes
            ? [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]] : @"/";
        BOOL network = AFVolumeDisplayName(root) != nil;

        NSString *title;
        NSImage *icon;
        if (network) {
            // NAS はディスクに触らない
            title = isVolumeRoot ? AFVolumeDisplayName(root) : [path lastPathComponent];
            icon = isVolumeRoot ? [ws iconForFileType:NSFileTypeForHFSTypeCode('srvr')] : folderIcon;
        } else {
            title = [fm displayNameAtPath:path];
            // 特別なアイコンを持ちうるのはボリュームと、ホーム周りなど浅い階層だけ
            icon = (isVolumeRoot || [parts count] <= 4) ? [ws iconForFile:path] : folderIcon;
        }
        icon = [[icon copy] autorelease];
        AFSetImageSize(icon, NSMakeSize(16, 16));

        NSMenuItem *item = [menu addItemWithTitle:(title != nil ? title : path)
                                           action:@selector(goToPlace:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:path];
        [item setImage:icon];

        if (isVolumeRoot) break;
        path = [path stringByDeletingLastPathComponent];
    }
    return menu;
}

- (IBAction)goToPlace:(id)sender
{
    NSString *path = [sender representedObject];
    if (path != nil) {
        [self showPath:path pushHistory:YES];
    }
}

- (NSArray *)selectedEntries
{
    if (viewMode == AFViewModeColumn) {
        return [columnView selectedEntries];
    }
    if (viewMode == AFViewModeIcon) {
        return [iconView selectedEntries];
    }
    NSMutableArray *result = [NSMutableArray array];
    NSIndexSet *rows = [listView selectedRowIndexes];
    NSUInteger index = [rows firstIndex];
    while (index != NSNotFound) {
        if (index < [entries count]) {
            [result addObject:[entries objectAtIndex:index]];
        }
        index = [rows indexGreaterThanIndex:index];
    }
    return result;
}

// ---------------------------------------------------------------------------
// ファイル操作

// 新しい項目を作る・貼り付ける先のフォルダ
- (NSString *)targetFolder
{
    if (viewMode == AFViewModeColumn && columnView != nil) {
        NSString *folder = [columnView deepestFolderPath];
        if (folder != nil) return folder;
    }
    return currentPath;
}

- (void)showErrorMessage:(NSString *)message informative:(NSString *)info
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:message];
    if (info != nil) [alert setInformativeText:info];
    [alert addButtonWithTitle:AFLocalized(@"OK")];
    [alert beginSheetModalForWindow:[self window] modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
}

- (void)notifyChangedFolder:(NSString *)folder
{
    [[NSNotificationCenter defaultCenter] postNotificationName:AFFolderContentsChangedNotification object:folder];
}

- (void)folderContentsChanged:(NSNotification *)note
{
    NSString *folder = [[note object] stringByStandardizingPath];
    if (windowClosed || folder == nil || searching) return;
    if (viewMode == AFViewModeColumn) {
        [pendingSelectPath release];   // カラム表示では使わない
        pendingSelectPath = nil;
        pendingRename = NO;
        [columnView refreshFolder:folder];
    } else if ([folder isEqualToString:currentPath]) {
        [self reloadCurrentFolder];
    }
}

- (IBAction)newFolder:(id)sender
{
    NSString *folder = [self targetFolder];
    NSString *message = nil;
    NSString *created = [AFFileOperations createNewFolderIn:folder errorMessage:&message];
    if (created == nil) {
        [self showErrorMessage:AFLocalized(@"The folder couldn't be created.") informative:message];
        return;
    }
    // 読み込み直したら、新しいフォルダを選んで名前の編集を始める（Finder と同じ）
    [pendingSelectPath release];
    pendingSelectPath = [created copy];
    pendingRename = (viewMode != AFViewModeColumn);
    [self notifyChangedFolder:folder];
}

- (IBAction)renameSelection:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] != 1) {
        NSBeep();
        return;
    }
    AFFileEntry *entry = [selected objectAtIndex:0];
    if (viewMode == AFViewModeList) {
        // リスト表示: 行の中でそのまま編集する
        NSInteger row = [listView selectedRow];
        NSInteger column = [listView columnWithIdentifier:@"name"];
        if (row >= 0 && column >= 0) {
            allowInlineEdit = YES;
            [listView editColumn:column row:row withEvent:nil select:YES];
            allowInlineEdit = NO;
            // 拡張子より前だけを選ぶ
            NSText *editor = [listView currentEditor];
            NSString *name = [[entry path] lastPathComponent];
            NSString *extension = [name pathExtension];
            if (editor != nil && [extension length] > 0 && [extension length] < [name length] - 1) {
                [editor setSelectedRange:NSMakeRange(0, [name length] - [extension length] - 1)];
            }
        }
        return;
    }
    NSString *fileName = [[entry path] lastPathComponent];
    // アイコン表示: アイコンの下の名前をその場で編集する（Finder と同じ）
    if (viewMode == AFViewModeIcon) {
        NSUInteger index = [entries indexOfObjectIdenticalTo:entry];
        if (index != NSNotFound) {
            [iconView scrollSelectionToVisible];
            [AFInlineNameEditor setFontSize:[iconView textSize]];
            [AFInlineNameEditor editName:fileName inView:iconView rect:[iconView nameEditingRectForIndex:index]
                               multiline:YES target:self action:@selector(renameSheetDidEnd:context:)
                                 context:[entry path]];
            return;
        }
    }
    // カラム表示: 行の名前の部分をその場で編集する
    if (viewMode == AFViewModeColumn) {
        NSInteger row = -1;
        NSMatrix *matrix = [columnView matrixOfSingleSelection:&row];
        if (matrix != nil) {
            [matrix scrollCellToVisibleAtRow:row column:0];
            NSRect cellFrame = [matrix cellFrameAtRow:row column:0];
            // アイコン（16px）の右から、右端の三角の手前まで
            CGFloat left = AFColumnShowsIcons() ? 22 : 4;
            NSRect rect = NSMakeRect(NSMinX(cellFrame) + left, NSMinY(cellFrame),
                                     cellFrame.size.width - left - 14, cellFrame.size.height);
            [AFInlineNameEditor setFontSize:AFColumnTextSize()];
            [AFInlineNameEditor editName:fileName inView:matrix rect:rect multiline:NO
                                  target:self action:@selector(renameSheetDidEnd:context:) context:[entry path]];
            return;
        }
    }
    [AFRenameSheet beginWithName:fileName forWindow:[self window]
                          target:self selector:@selector(renameSheetDidEnd:context:) context:[entry path]];
}

- (void)renameEntryAtPath:(NSString *)oldPath toName:(NSString *)newName
{
    NSString *message = nil;
    NSString *newPath = [AFFileOperations renamePath:oldPath toName:newName errorMessage:&message];
    if (newPath == nil) {
        [self showErrorMessage:AFLocalized(@"The name can't be changed.") informative:message];
        return;
    }
    [pendingSelectPath release];
    pendingSelectPath = [newPath copy];
    pendingRename = NO;
    if (![newPath isEqualToString:oldPath]) {
        [AFFileOperations registerUndoMoveBack:[NSArray arrayWithObject:[NSArray arrayWithObjects:oldPath, newPath, nil]]
                                    actionName:AFLocalized(@"Rename")];
    }
    [self notifyChangedFolder:[oldPath stringByDeletingLastPathComponent]];
}

- (void)renameSheetDidEnd:(NSString *)newName context:(id)oldPath
{
    [self renameEntryAtPath:oldPath toName:newName];
}

- (BOOL)tableView:(NSTableView *)tableView shouldEditTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    return allowInlineEdit && [[column identifier] isEqualToString:@"name"];
}

- (void)tableView:(NSTableView *)tableView setObjectValue:(id)value
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[entries count]) return;
    AFFileEntry *entry = [entries objectAtIndex:row];
    // 表示名（「デスクトップ」など）のまま確定したときは何もしない
    if ([value isEqualToString:[entry name]] || [value isEqualToString:[[entry path] lastPathComponent]]) return;
    [self renameEntryAtPath:[entry path] toName:value];
}

- (IBAction)duplicateSelection:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) return;
    NSString *folder = [[[selected objectAtIndex:0] path] stringByDeletingLastPathComponent];
    [statusField setStringValue:AFLocalized(@"Copying...")];
    [AFFileOperations copyPaths:[selected valueForKey:@"path"] toFolder:folder duplicate:YES
                         target:self selector:@selector(copyFinished:)];
}

- (void)copyFinished:(NSDictionary *)result
{
    NSArray *created = [result objectForKey:@"paths"];
    NSArray *errors = [result objectForKey:@"errors"];
    if ([created count] > 0) {
        [pendingSelectPath release];
        pendingSelectPath = [[created lastObject] copy];
        pendingRename = NO;
    }
    [self notifyChangedFolder:[result objectForKey:@"folder"]];
    // 取り消しの記録: 移動なら元の場所へ戻す、コピーならできたものをゴミ箱へ
    BOOL wasMove = [[result objectForKey:@"move"] boolValue];
    if (wasMove) {
        NSArray *sources = [result objectForKey:@"sources"];
        NSMutableArray *pairs = [NSMutableArray array];
        NSUInteger i;
        for (i = 0; i < [created count] && i < [sources count]; i++) {
            [pairs addObject:[NSArray arrayWithObjects:[sources objectAtIndex:i], [created objectAtIndex:i], nil]];
        }
        [AFFileOperations registerUndoMoveBack:pairs actionName:AFLocalized(@"Move")];
    } else {
        [AFFileOperations registerUndoTrashPaths:created actionName:AFLocalized(@"Copy")];
    }
    // 移動なら、移動元のフォルダも中身が減っている
    NSEnumerator *e = [[result objectForKey:@"sourceFolders"] objectEnumerator];
    NSString *sourceFolder;
    while ((sourceFolder = [e nextObject]) != nil) {
        [self notifyChangedFolder:sourceFolder];
    }
    if ([errors count] > 0 && !windowClosed) {
        BOOL moved = [[result objectForKey:@"move"] boolValue];
        [self showErrorMessage:(moved ? AFLocalized(@"Some items couldn't be moved.")
                                      : AFLocalized(@"Some items couldn't be copied."))
                   informative:[[errors valueForKey:@"lastPathComponent"] componentsJoinedByString:@", "]];
    }
    [self updateStatus];
}

// ---------------------------------------------------------------------------
// 取り出し（⌘E）

// 取り出す対象: 選んでいる項目のうちボリュームそのもの。無ければ今いるボリューム。
- (NSArray *)volumesToEject
{
    NSMutableArray *result = [NSMutableArray array];
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        if (AFIsEjectableVolume([entry path])) [result addObject:[entry path]];
    }
    if ([result count] == 0 && currentPath != nil) {
        NSArray *parts = [currentPath pathComponents];
        if ([parts count] >= 3 && [[parts objectAtIndex:1] isEqualToString:@"Volumes"]) {
            NSString *root = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]];
            if (AFIsEjectableVolume(root)) [result addObject:root];
        }
    }
    return result;
}

- (IBAction)eject:(id)sender
{
    NSArray *volumes = [self volumesToEject];
    if ([volumes count] == 0) {
        NSBeep();
        return;
    }
    NSEnumerator *e = [volumes objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        AFEjectVolume(path);
    }
}

// ---------------------------------------------------------------------------
// サイドバーに追加（⌘T）: 選んでいるフォルダ。何も選んでいなければ今いるフォルダ。

- (NSArray *)foldersToAddToSidebar
{
    NSMutableArray *result = [NSMutableArray array];
    NSArray *selected = [self selectedEntries];
    NSEnumerator *e = [selected objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        if ([entry isFolder]) [result addObject:[entry path]];
    }
    if ([selected count] == 0 && currentPath != nil) [result addObject:currentPath];
    return result;
}

- (IBAction)addToSidebar:(id)sender
{
    NSArray *folders = [self foldersToAddToSidebar];
    if ([folders count] == 0) {
        NSBeep();
        return;
    }
    AFAddSidebarPlaces(folders);
}

- (void)volumeDidUnmount:(NSNotification *)note
{
    NSString *device = [[note userInfo] objectForKey:@"NSDevicePath"];
    if (device == nil || currentPath == nil) return;
    if ([currentPath isEqualToString:device]
        || [currentPath hasPrefix:[device stringByAppendingString:@"/"]]) {
        [self showPath:NSHomeDirectory() pushHistory:YES];
    }
}

- (IBAction)moveSelectionToTrash:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) return;
    NSArray *paths = [selected valueForKey:@"path"];
    NSArray *trashed = nil;
    if ([AFFileOperations moveToTrash:paths trashedPairs:&trashed]) {
        // 取り消すとゴミ箱から元の場所へ戻す（ゴミ箱を使えなかったものは戻せない）
        [AFFileOperations registerUndoMoveBack:trashed actionName:AFLocalized(@"Move to Trash")];
        NSMutableSet *folders = [NSMutableSet set];
        NSEnumerator *e = [paths objectEnumerator];
        NSString *p;
        while ((p = [e nextObject]) != nil) {
            [folders addObject:[p stringByDeletingLastPathComponent]];
        }
        e = [folders objectEnumerator];
        while ((p = [e nextObject]) != nil) {
            [self notifyChangedFolder:p];
        }
    }
}

// ---------------------------------------------------------------------------
// 右クリック（コンテキスト）メニュー（Snow Leopard の Finder と同じ並び）。
// 項目の target は nil にして、レスポンダチェーンでこのウインドウに届ける（有効・無効も同じ判断）

- (NSMenu *)contextMenuForView:(id)view
{
    NSArray *selected = [self selectedEntries];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    if ([selected count] > 0) {
        NSString *what = ([selected count] == 1)
            ? [NSString stringWithFormat:AFLocalized(@"\"%@\""), [[selected objectAtIndex:0] name]]
            : [NSString stringWithFormat:AFLocalized(@"%lu Items"), (unsigned long)[selected count]];
        [menu addItemWithTitle:AFLocalized(@"Open") action:@selector(openSelection:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:AFLocalized(@"Move to Trash") action:@selector(moveSelectionToTrash:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:AFLocalized(@"Get Info") action:@selector(getInfo:) keyEquivalent:@""];
        [menu addItemWithTitle:AFLocalized(@"Rename...") action:@selector(renameSelection:) keyEquivalent:@""];
        [menu addItemWithTitle:AFLocalized(@"Duplicate") action:@selector(duplicateSelection:) keyEquivalent:@""];
        [menu addItemWithTitle:[NSString stringWithFormat:AFLocalized(@"Quick Look %@"), what]
                        action:@selector(toggleQuickLook:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:[NSString stringWithFormat:AFLocalized(@"Copy %@"), what]
                        action:@selector(copy:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        if ([NSMenuItem instancesRespondToSelector:@selector(setView:)]) {
            // 10.5 以降: Snow Leopard と同じく、色の丸をメニューの中に直接並べる
            int current = [[selected objectAtIndex:0] labelIndex];
            NSEnumerator *le = [selected objectEnumerator];
            AFFileEntry *one;
            while ((one = [le nextObject]) != nil) {
                if ([one labelIndex] != current) { current = -1; break; }
            }
            [menu addItem:AFMakeLabelPickerMenuItem(self, @selector(applyLabelNumber:), current)];
        } else {
            NSMenuItem *labelItem = [menu addItemWithTitle:AFLocalized(@"Label:") action:NULL keyEquivalent:@""];
            [labelItem setSubmenu:AFMakeLabelMenu()];
        }
    } else {
        [menu addItemWithTitle:AFLocalized(@"New Folder") action:@selector(newFolder:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:AFLocalized(@"Get Info") action:@selector(getInfo:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItemWithTitle:AFLocalized(@"Paste Item") action:@selector(paste:) keyEquivalent:@""];
        [menu addItem:[NSMenuItem separatorItem]];
        if (viewMode != AFViewModeColumn) {
            NSMenuItem *arrangeItem = [menu addItemWithTitle:AFLocalized(@"Arrange By") action:NULL keyEquivalent:@""];
            [arrangeItem setSubmenu:AFMakeArrangeMenu(NO)];
        }
        [menu addItemWithTitle:AFLocalized(@"Show View Options") action:@selector(toggleViewOptions:) keyEquivalent:@""];
    }
    return menu;
}

// 概要を見る（⌃⌘I）: 選んだ項目をまとめた情報。何も選んでいなければ今のフォルダ
- (NSArray *)entriesForInfo
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] > 0) return selected;
    NSString *folder = [self targetFolder];
    if (folder == nil) return [NSArray array];
    NSString *name = [folder isEqualToString:@"/"] ? [[NSFileManager defaultManager] displayNameAtPath:@"/"]
                                                    : [folder lastPathComponent];
    if (AFVolumeDisplayName(folder) != nil) name = AFVolumeDisplayName(folder);
    AFFileEntry *entry = [[[AFFileEntry alloc] initWithPath:folder name:name isDirectory:YES size:0
                                           modificationDate:nil onNetworkVolume:currentIsNetwork] autorelease];
    return [NSArray arrayWithObject:entry];
}

- (IBAction)getSummaryInfo:(id)sender
{
    [AFSummaryPanelController showSummaryForEntries:[self entriesForInfo]];
}

// インスペクタ（⌥⌘I）: 手前のウインドウの選択に合わせて中身が変わる
- (IBAction)toggleInspector:(id)sender
{
    [AFSummaryPanelController toggleInspector];
    [self updateInspector];
}

- (void)updateInspector
{
    if (![AFSummaryPanelController isInspectorVisible] || ![[self window] isMainWindow]) return;
    [AFSummaryPanelController inspectorShowEntries:[self entriesForInfo]];
}

- (void)labelsChanged:(NSNotification *)note
{
    [listView setNeedsDisplay:YES];
    [iconView setNeedsDisplay:YES];
    [[columnView view] setNeedsDisplay:YES];
}

- (IBAction)getInfo:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) {
        // 何も選んでいなければ、今のフォルダの情報（Finder と同じ）
        [AFInfoPanelController showInfoForPath:[self targetFolder]];
        return;
    }
    // たくさん選んでいるときに大量のパネルが開かないよう、10個まで
    NSUInteger count = [selected count] < 10 ? [selected count] : 10;
    NSUInteger i;
    for (i = 0; i < count; i++) {
        [AFInfoPanelController showInfoForPath:[[selected objectAtIndex:i] path]];
    }
}

- (IBAction)copy:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) return;
    [AFFileOperations writePathsToPasteboard:[selected valueForKey:@"path"]];
}

- (IBAction)paste:(id)sender
{
    NSArray *paths = [AFFileOperations pathsFromPasteboard];
    if ([paths count] == 0) return;
    [statusField setStringValue:AFLocalized(@"Copying...")];
    [AFFileOperations copyPaths:paths toFolder:[self targetFolder] duplicate:NO
                         target:self selector:@selector(copyFinished:)];
}

- (IBAction)openSelection:(id)sender
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) return;

    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSEnumerator *e = [selected objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        // .app などのパッケージはフォルダでも「ファイル」として開く
        BOOL isFolder = [entry isDirectory] && ![ws isFilePackageAtPath:[entry path]];
        if (isFolder && [selected count] == 1) {
            [self showPath:[entry path] pushHistory:YES];
        } else if (isFolder) {
            // 複数のフォルダは、それぞれ新しいウインドウで開く
            [[NSApp delegate] performSelector:@selector(openBrowserWindowAtPath:) withObject:[entry path]];
        } else {
            [ws openFile:[entry path]];
        }
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL action = [item action];
    if (action == @selector(renameSelection:)) return [[self selectedEntries] count] == 1;
    if (action == @selector(duplicateSelection:) || action == @selector(moveSelectionToTrash:)
        || action == @selector(copy:)) {
        return [[self selectedEntries] count] > 0;
    }
    if (action == @selector(paste:)) return [[AFFileOperations pathsFromPasteboard] count] > 0;
    if (action == @selector(goBack:)) return historyIndex > 0;
    if (action == @selector(goForward:)) return historyIndex < (int)[history count] - 1;
    if (action == @selector(goToEnclosingFolder:)) return ![currentPath isEqualToString:@"/"];
    if (action == @selector(toggleInspector:)) {
        [item setTitle:([AFSummaryPanelController isInspectorVisible] ? AFLocalized(@"Hide Inspector")
                                                                       : AFLocalized(@"Show Inspector"))];
        return YES;
    }
    if (action == @selector(toggleViewOptions:)) {
        [item setTitle:([[AFViewOptionsPanel sharedPanel] isVisible] ? AFLocalized(@"Hide View Options")
                                                                      : AFLocalized(@"Show View Options"))];
        return YES;
    }
    if (action == @selector(eject:)) return [[self volumesToEject] count] > 0;
    if (action == @selector(addToSidebar:)) return [[self foldersToAddToSidebar] count] > 0;
    if (action == @selector(arrangeBy:)) {
        [item setState:([[item representedObject] isEqualToString:sortKey] ? NSOnState : NSOffState)];
        return viewMode != AFViewModeColumn;
    }
    if (action == @selector(applyLabel:)) {
        NSArray *selected = [self selectedEntries];
        BOOL all = [selected count] > 0;
        NSEnumerator *e = [selected objectEnumerator];
        AFFileEntry *entry;
        while ((entry = [e nextObject]) != nil) {
            if ([entry labelIndex] != [item tag]) all = NO;
        }
        [item setState:(all ? NSOnState : NSOffState)];
        return [selected count] > 0;
    }
    if (action == @selector(openSelection:) || action == @selector(toggleQuickLook:)) {
        return [[self selectedEntries] count] > 0;
    }
    if (action == @selector(selectViewMode:)) {
        [item setState:([item tag] == viewMode ? NSOnState : NSOffState)];
        return !(searching && [item tag] == AFViewModeColumn);
    }
    return YES;
}

// ---------------------------------------------------------------------------
// ドラッグ＆ドロップ（リスト・アイコン・サイドバー共通の判断と処理）

NSArray *AFPathsFromDraggingInfo(id <NSDraggingInfo> info)
{
    NSPasteboard *pboard = [info draggingPasteboard];
    if (![[pboard types] containsObject:NSFilenamesPboardType]) return [NSArray array];
    id list = [pboard propertyListForType:NSFilenamesPboardType];
    return [list isKindOfClass:[NSArray class]] ? list : [NSArray array];
}

// Finder と同じ決まり:
//   同じボリュームの中 → 移動 / 別のボリュームへ → コピー
//   option を押しながら → いつもコピー / ⌘を押しながら → いつも移動
- (NSDragOperation)dragOperationForDrop:(id <NSDraggingInfo>)info toFolder:(NSString *)folder
{
    if (folder == nil) folder = [self targetFolder];
    if (folder == nil) return NSDragOperationNone;
    folder = [folder stringByStandardizingPath];

    NSArray *paths = AFPathsFromDraggingInfo(info);
    if ([paths count] == 0) return NSDragOperationNone;

    BOOL allAlreadyThere = YES;
    BOOL sameVolume = YES;
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        path = [path stringByStandardizingPath];
        // フォルダを自分自身やその中へは落とせない
        if ([folder isEqualToString:path] || [folder hasPrefix:[path stringByAppendingString:@"/"]]) {
            return NSDragOperationNone;
        }
        if (![[path stringByDeletingLastPathComponent] isEqualToString:folder]) allAlreadyThere = NO;
        if (![AFFileOperations path:path isOnSameVolumeAs:folder]) sameVolume = NO;
    }

    NSDragOperation mask = [info draggingSourceOperationMask];
    BOOL canMove = (mask & (NSDragOperationMove | NSDragOperationGeneric)) != 0;
    BOOL canCopy = (mask & NSDragOperationCopy) != 0;
    BOOL move;
    if (canMove && canCopy) {
        move = sameVolume;
    } else if (canMove) {
        move = YES;         // ⌘ドラッグ
    } else if (canCopy) {
        move = NO;          // option ドラッグ
    } else {
        return NSDragOperationNone;
    }
    if (move) {
        if (allAlreadyThere) return NSDragOperationNone;   // 同じ場所への移動は何もしない
        return (mask & NSDragOperationMove) ? NSDragOperationMove : NSDragOperationGeneric;
    }
    return NSDragOperationCopy;
}

- (BOOL)performDrop:(id <NSDraggingInfo>)info toFolder:(NSString *)folder
{
    NSDragOperation operation = [self dragOperationForDrop:info toFolder:folder];
    if (operation == NSDragOperationNone) return NO;
    if (folder == nil) folder = [self targetFolder];
    NSArray *paths = AFPathsFromDraggingInfo(info);
    if (operation == NSDragOperationCopy) {
        [statusField setStringValue:AFLocalized(@"Copying...")];
        [AFFileOperations copyPaths:paths toFolder:folder duplicate:NO
                             target:self selector:@selector(copyFinished:)];
    } else {
        [statusField setStringValue:AFLocalized(@"Moving...")];
        [AFFileOperations movePaths:paths toFolder:folder
                             target:self selector:@selector(copyFinished:)];
    }
    return YES;
}

// リスト表示: ドラッグ元
- (BOOL)tableView:(NSTableView *)tableView writeRowsWithIndexes:(NSIndexSet *)rows toPasteboard:(NSPasteboard *)pboard
{
    NSMutableArray *paths = [NSMutableArray array];
    NSUInteger index = [rows firstIndex];
    while (index != NSNotFound) {
        if (index < [entries count]) [paths addObject:[[entries objectAtIndex:index] path]];
        index = [rows indexGreaterThanIndex:index];
    }
    if ([paths count] == 0) return NO;
    [pboard declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [pboard setPropertyList:paths forType:NSFilenamesPboardType];
    return YES;
}

// ---------------------------------------------------------------------------
// スプリングローディング（Snow Leopard と同じ）
// ドラッグしたままフォルダの上でしばらく待つと、そのフォルダをこのウインドウで開く。
// ボタンを離したら（落としても、やめても）、元のフォルダに戻る。

static BOOL AFSpringLoadingEnabled(void)
{
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:@"com.apple.springing.enabled"];
    return value == nil ? YES : [value boolValue];
}

// 待つ時間（システム環境設定の値があればそれ）
static NSTimeInterval AFSpringLoadingDelay(void)
{
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:@"com.apple.springing.delay"];
    NSTimeInterval delay = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0.5;
    return (delay > 0.05 && delay < 5.0) ? delay : 0.5;
}

// ドラッグ中も動くよう、いろいろなランループのモードに入れる
static NSTimer *AFScheduleTimer(NSTimeInterval interval, id target, SEL selector, BOOL repeats)
{
    NSTimer *timer = [NSTimer timerWithTimeInterval:interval target:target selector:selector
                                           userInfo:nil repeats:repeats];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    [loop addTimer:timer forMode:NSDefaultRunLoopMode];
    [loop addTimer:timer forMode:NSEventTrackingRunLoopMode];
    [loop addTimer:timer forMode:NSModalPanelRunLoopMode];
    return [timer retain];
}

- (void)cancelSpringTimer
{
    [springTimer invalidate];
    [springTimer release];
    springTimer = nil;
}

- (void)springLoadHover:(NSString *)folder
{
    if (!AFSpringLoadingEnabled() || windowClosed) return;
    if (folder == nil) {
        [self cancelSpringTimer];
        [springTarget release];
        springTarget = nil;
        return;
    }
    folder = [folder stringByStandardizingPath];
    if (springTarget != nil && [folder isEqualToString:springTarget]) {
        // タイマーがドラッグ中に動かない OS に備えて、ここでも時間を見る
        if ([NSDate timeIntervalSinceReferenceDate] - springHoverStart >= AFSpringLoadingDelay()) {
            [self springOpen];
        }
        return;
    }
    [springTarget release];
    springTarget = [folder copy];
    springHoverStart = [NSDate timeIntervalSinceReferenceDate];
    [self cancelSpringTimer];
    springTimer = AFScheduleTimer(AFSpringLoadingDelay(), self, @selector(springTimerFired:), NO);
}

- (void)springTimerFired:(NSTimer *)timer
{
    // ウインドウの外へ出ていたら開かない
    if (!NSPointInRect([NSEvent mouseLocation], [[self window] frame])) {
        [self springLoadHover:nil];
        return;
    }
    [self springOpen];
}

- (void)springOpen
{
    NSString *folder = [[springTarget retain] autorelease];
    [self cancelSpringTimer];
    [springTarget release];
    springTarget = nil;
    if (folder == nil) return;

    if (springOrigin == nil) {
        // 最初に開いたときだけ、戻り先を覚えて、ボタンが離されるのを見張る
        springOrigin = [[self targetFolder] copy];
        springOriginRoot = [currentPath copy];
        springWatchTimer = AFScheduleTimer(0.15, self, @selector(springWatch:), YES);
    }
    if (viewMode == AFViewModeColumn) {
        [columnView revealFolder:folder];
    } else {
        [self showPath:folder pushHistory:NO];
    }
}

- (void)springWatch:(NSTimer *)timer
{
    if (CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)) return;
    [springWatchTimer invalidate];
    [springWatchTimer release];
    springWatchTimer = nil;
    [self springLoadHover:nil];
    // 落とした場合のコピー／移動が始まってから戻る
    [self performSelector:@selector(springRestore) withObject:nil afterDelay:0.4];
}

- (void)springRestore
{
    NSString *origin = [springOrigin autorelease];
    NSString *root = [springOriginRoot autorelease];
    springOrigin = nil;
    springOriginRoot = nil;
    if (origin == nil || windowClosed) return;
    if (viewMode == AFViewModeColumn) {
        if (root != nil) [columnView setRootPath:root];
        [columnView revealFolder:origin];
    } else {
        [self showPath:origin pushHistory:NO];
    }
}

// リスト表示: ドロップ先。フォルダの行の上ならそのフォルダ、それ以外は今のフォルダ
- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id <NSDraggingInfo>)info
                 proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation
{
    if (operation == NSTableViewDropOn && row >= 0 && row < (NSInteger)[entries count]) {
        AFFileEntry *entry = [entries objectAtIndex:row];
        if ([entry isFolder]) {
            NSDragOperation op = [self dragOperationForDrop:info toFolder:[entry path]];
            if (op != NSDragOperationNone) {
                [self springLoadHover:[entry path]];
                return op;
            }
        }
    }
    [self springLoadHover:nil];
    // 表全体を落とし先にする（行の強調ではなく、表のまわりが強調される）
    [tableView setDropRow:-1 dropOperation:NSTableViewDropOn];
    return [self dragOperationForDrop:info toFolder:nil];
}

- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id <NSDraggingInfo>)info
              row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation
{
    NSString *folder = nil;
    if (row >= 0 && row < (NSInteger)[entries count]) {
        AFFileEntry *entry = [entries objectAtIndex:row];
        if ([entry isFolder]) folder = [entry path];
    }
    return [self performDrop:info toFolder:folder];
}

// ---------------------------------------------------------------------------
// ラベル

- (int)labelForRow:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[entries count]) return 0;
    return [(AFFileEntry *)[entries objectAtIndex:row] labelIndex];
}

// 右クリックのメニューの色の丸から
- (void)applyLabelNumber:(NSNumber *)number
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""] autorelease];
    [item setTag:[number intValue]];
    [self applyLabel:item];
}

- (IBAction)applyLabel:(id)sender
{
    int label = (int)[sender tag];
    BOOL failed = NO;
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        if (AFWriteLabelAtPath([entry path], label)) {
            [entry setLabelIndex:label];
        } else {
            failed = YES;
        }
    }
    if (failed) NSBeep();   // NAS など、ラベルを付けられない場所
    // フォルダの中身は変わらない（監視の知らせは来ない）ので、その場で描き直す
    [listView setNeedsDisplay:YES];
    [iconView setNeedsDisplay:YES];
    [[columnView view] setNeedsDisplay:YES];
}

// ---------------------------------------------------------------------------
// Quick Look（スペースキー・⌘Y）

- (NSArray *)quickLookURLs
{
    NSMutableArray *urls = [NSMutableArray array];
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        [urls addObject:[NSURL fileURLWithPath:[entry path]]];
    }
    return urls;
}

- (IBAction)toggleQuickLook:(id)sender
{
    Class panelClass = AFQuickLookPanelClass();

    // 10.6 以降: 公開 API。中身はデータソース（このコントローラ）から渡す
    if (AFHasModernQuickLook()) {
        id panel = AFVisibleModernQuickLookPanel();
        if (panel != nil) {
            [panel orderOut:nil];
            return;
        }
        [quickLookURLs release];
        quickLookURLs = [[self quickLookURLs] retain];
        if ([quickLookURLs count] == 0) {
            NSBeep();
            return;
        }
        [[panelClass sharedPreviewPanel] makeKeyAndOrderFront:nil];
        return;
    }

    NSArray *urls = [self quickLookURLs];

    // 10.5: 非公開だった頃の API
    if (panelClass != Nil && [panelClass instancesRespondToSelector:@selector(setURLs:currentIndex:preservingDisplayState:)]) {
        id panel = [panelClass sharedPreviewPanel];
        if ([panel isVisible]) {
            [panel orderOut:nil];
            return;
        }
        if ([urls count] == 0) {
            NSBeep();
            return;
        }
        [panel setURLs:urls currentIndex:0 preservingDisplayState:YES];
        [panel makeKeyAndOrderFront:nil];
        return;
    }

    // Tiger: AquaFinder の中のプレビューパネル。矢印キーは一覧の選択を動かし、
    // パネルはそれを追いかける（quickLookSelectionChanged）
    AFPreviewController *preview = [AFPreviewController sharedController];
    if ([preview isVisible]) {
        [preview close];
        return;
    }
    [self showBuiltInPreview];
}

- (void)showBuiltInPreview
{
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) {
        NSBeep();
        return;
    }
    // 前後の画像を先に読んでおくための、表示順の一覧（カラム表示では選んでいる列の中身）
    NSArray *neighbors = (viewMode == AFViewModeColumn) ? [columnView entriesOfSelectedColumn] : entries;
    [[AFPreviewController sharedController] showEntry:[selected lastObject] neighbors:neighbors owner:self];
}

// 選択が変わったら、開いている Quick Look の中身も追いかける
- (void)quickLookSelectionChanged
{
    [self updateInspector];
    AFPreviewController *preview = [AFPreviewController sharedController];
    if ([preview isVisible] && [preview owner] == self) {
        if ([[self selectedEntries] count] > 0) [self showBuiltInPreview];
        return;
    }
    id panel = AFVisibleModernQuickLookPanel();
    if (panel == nil || (id)[panel dataSource] != (id)self) return;
    NSArray *urls = [self quickLookURLs];
    if ([urls count] == 0) return;   // 何も選んでいないときは今の表示のまま
    [quickLookURLs release];
    quickLookURLs = [urls retain];
    [panel reloadData];
}

- (void)iconViewSelectionDidChange:(id)view
{
    [self quickLookSelectionChanged];
    if (searching) [self updateSearchStatus];   // 選んだ項目の場所を出す
}

- (void)tableViewSelectionDidChange:(NSNotification *)note
{
    [self quickLookSelectionChanged];
    if (searching) [self updateSearchStatus];
}

// QLPreviewPanelController（10.6 以降。パネルがレスポンダチェーンから呼ぶ）
- (BOOL)acceptsPreviewPanelControl:(id)panel
{
    return YES;
}

- (void)beginPreviewPanelControl:(id)panel
{
    if (quickLookURLs == nil) quickLookURLs = [[self quickLookURLs] retain];
    [panel setDataSource:(id)self];
    [panel setDelegate:(id)self];
}

- (void)endPreviewPanelControl:(id)panel
{
    [panel setDataSource:nil];
    [panel setDelegate:nil];
    [quickLookURLs release];
    quickLookURLs = nil;
}

// QLPreviewPanelDataSource
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(id)panel
{
    return (NSInteger)[quickLookURLs count];
}

- (id)previewPanel:(id)panel previewItemAtIndex:(NSInteger)index
{
    if (index < 0 || index >= (NSInteger)[quickLookURLs count]) return nil;
    return [quickLookURLs objectAtIndex:index];
}

// QLPreviewPanelDelegate: パネルが前にあっても、スペースで閉じ、矢印で選択を動かせるように
- (BOOL)previewPanel:(id)panel handleEvent:(NSEvent *)event
{
    if ([event type] != NSKeyDown) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars isEqualToString:@" "]) {
        [panel orderOut:nil];
        return YES;
    }
    // 一覧（リスト・アイコン・カラムの列）に渡して選択を動かす
    NSResponder *responder = [[self window] firstResponder];
    if (responder == nil || responder == [self window]) return NO;
    [responder keyDown:event];
    return YES;
}

// ---------------------------------------------------------------------------
// リスト表示のデータソース／デリゲート

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return (NSInteger)[entries count];
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    AFFileEntry *entry = [entries objectAtIndex:row];
    NSString *identifier = [column identifier];
    if ([identifier isEqualToString:@"name"]) {
        return [entry name];
    }
    if ([identifier isEqualToString:@"date"]) {
        return AFFormatDate([entry modificationDate]);
    }
    if ([identifier isEqualToString:@"size"]) {
        return [entry isDirectory] ? @"--" : AFFormatByteCount([entry size]);
    }
    if ([identifier isEqualToString:@"kind"]) {
        return [entry kind];
    }
    return nil;
}

// ---------------------------------------------------------------------------
// 並べ替え（リスト表示の列見出しをクリック。もう一度クリックで逆順）

- (void)tableView:(NSTableView *)tableView didClickTableColumn:(NSTableColumn *)column
{
    NSString *key = [column identifier];
    if ([key isEqualToString:sortKey]) {
        sortAscending = !sortAscending;
    } else {
        [sortKey release];
        sortKey = [key copy];
        // 日付とサイズは新しい順・大きい順から（Finder と同じ）
        sortAscending = !([key isEqualToString:@"date"] || [key isEqualToString:@"size"]);
    }
    [self applySort];
}

// 表示 > 整頓順序
- (IBAction)arrangeBy:(id)sender
{
    NSString *key = [sender representedObject];
    if (key == nil) return;
    [sortKey release];
    sortKey = [key copy];
    // 日付とサイズは新しい順・大きい順（Finder と同じ）
    sortAscending = !([key isEqualToString:@"date"] || [key isEqualToString:@"created"]
                      || [key isEqualToString:@"size"]);
    [self applySort];
}

- (void)applySort
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:sortKey forKey:kSortKeyDefaultsKey];
    [defaults setBool:sortAscending forKey:kSortAscendingDefaultsKey];

    NSArray *selected = [self selectedEntries];
    NSArray *sorted = AFSortEntries(entries, sortKey, sortAscending);
    [entries release];
    entries = [sorted retain];
    [listView reloadData];

    // 並べ替えても、選んでいた項目は選んだままにする
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    NSEnumerator *e = [selected objectEnumerator];
    id entry;
    while ((entry = [e nextObject]) != nil) {
        NSUInteger index = [entries indexOfObjectIdenticalTo:entry];
        if (index != NSNotFound) [rows addIndex:index];
    }
    [listView selectRowIndexes:rows byExtendingSelection:NO];
    [iconView setEntries:entries];
    [iconView selectEntriesWithPaths:[NSSet setWithArray:[selected valueForKey:@"path"]]];
    [self updateSortIndicator];
}

- (void)updateSortIndicator
{
    NSEnumerator *e = [[listView tableColumns] objectEnumerator];
    NSTableColumn *column;
    while ((column = [e nextObject]) != nil) {
        if ([[column identifier] isEqualToString:sortKey]) {
            NSString *imageName = sortAscending ? @"NSAscendingSortIndicator" : @"NSDescendingSortIndicator";
            [listView setIndicatorImage:[NSImage imageNamed:imageName] inTableColumn:column];
            [listView setHighlightedTableColumn:column];
        } else {
            [listView setIndicatorImage:nil inTableColumn:column];
        }
    }
}

- (void)tableView:(NSTableView *)tableView willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    if ([[column identifier] isEqualToString:@"name"]) {
        // アイコンは画面に出る行の分だけ、ここで初めて取得する
        AFFileEntry *entry = [entries objectAtIndex:row];
        [(AFIconTextCell *)cell setIcon:(AFListIconSize() > 16 ? [entry iconForSize:32] : [entry icon])];
    }
}

@end
