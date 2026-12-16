// AFBrowserWindowController.m

#import "AFBrowserWindowController.h"
#import "AFSidebarController.h"
#import "AFDirectoryLoader.h"
#import "AFFileEntry.h"
#import "AFFormatters.h"
#import "AFIconTextCell.h"
#import "AFColumnViewController.h"
#import "AFIconView.h"

static NSString * const kNavigationItemID = @"AFNavigationItem";
static NSString * const kViewModeItemID = @"AFViewModeItem";
static NSString * const kViewModeDefaultsKey = @"AFViewMode";
static const CGFloat kSidebarWidth = 170.0;
static const CGFloat kStatusBarHeight = 22.0;

// ---------------------------------------------------------------------------
// ⌘↓ で「開く」ためのリスト表示。メニューの「開く」は ⌘O が使っているので、
// キー入力を直接見て判定する。

@interface AFListTableView : NSTableView
@end

@implementation AFListTableView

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
@end

@implementation AFBrowserWindowController

- (id)initWithPath:(NSString *)path
{
    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask
                     | NSResizableWindowMask | NSUnifiedTitleAndToolbarWindowMask;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 460)
                                                   styleMask:style
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setMinSize:NSMakeSize(480, 260)];
    [window setReleasedWhenClosed:NO];

    self = [super initWithWindow:window];
    [window release];
    if (self) {
        history = [[NSMutableArray alloc] init];
        historyIndex = -1;
        entries = [[NSArray alloc] init];

        [window setDelegate:(id)self];
        viewMode = AFViewModeList;
        [self buildToolbar];
        [self buildContent];
        [window center];

        [self showPath:path pushHistory:YES];

        // 前回選んでいた表示モードで開く
        NSNumber *saved = [[NSUserDefaults standardUserDefaults] objectForKey:kViewModeDefaultsKey];
        [self setViewMode:(saved != nil ? [saved intValue] : AFViewModeList)];
    }
    return self;
}

- (void)dealloc
{
    [sidebar setDelegate:nil];
    [listView setDataSource:nil];
    [listView setDelegate:nil];
    [currentPath release];
    [history release];
    [entries release];
    [sidebar release];
    [splitView release];
    [listView release];
    [statusField release];
    [navigationControl release];
    [viewModeControl release];
    [contentContainer release];
    [listScrollView release];
    [iconScrollView release];
    [iconView release];
    [columnView setDelegate:nil];
    [columnView release];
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
    [viewModeControl setTarget:self];
    [viewModeControl setAction:@selector(viewModeClicked:)];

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
    return nil;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
    return [NSArray arrayWithObjects:kNavigationItemID, NSToolbarFlexibleSpaceItemIdentifier,
                                     kViewModeItemID, nil];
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
        [column setEditable:NO];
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
    [iconScrollView setDocumentView:iconView];
    [contentContainer addSubview:listScrollView];
    [splitView addSubview:contentContainer];
    [content addSubview:splitView];

    [[self window] setInitialFirstResponder:listView];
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

- (CGFloat)splitView:(NSSplitView *)sender constrainMinCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
    return 120.0;
}

- (CGFloat)splitView:(NSSplitView *)sender constrainMaxCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
    return 320.0;
}

// ---------------------------------------------------------------------------
// フォルダの移動と読み込み

- (void)showPath:(NSString *)path pushHistory:(BOOL)push
{
    if (path == nil) return;
    path = [path stringByStandardizingPath];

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

    // ウインドウのタイトル。NAS 上のフォルダはディスクに触らない名前で済ませる
    NSWindow *window = [self window];
    if ([path hasPrefix:@"/Volumes/"]) {
        // NAS のマウント先そのものなら、本当の共有名（DISK1_PT1 など）を出す
        NSString *volumeName = AFVolumeDisplayName(path);
        [window setTitle:(volumeName != nil ? volumeName : [path lastPathComponent])];
    } else {
        [window setRepresentedFilename:path];   // タイトルの左にフォルダのアイコンが付く
        [window setTitle:[[NSFileManager defaultManager] displayNameAtPath:path]];
    }

    [sidebar highlightPath:path];
    [self updateNavigationControl];
    if (viewMode == AFViewModeColumn) {
        [columnView setRootPath:path];
    }

    // 中身はまっさらにしてから読み込む（前のフォルダの中身が一瞬見えないように）
    [entries release];
    entries = [[NSArray alloc] init];
    [listView deselectAll:nil];
    [listView reloadData];
    [iconView setEntries:entries];
    [self reloadCurrentFolder];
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

    // 読み直しでも、選んでいた項目の選択は残す
    NSMutableSet *selectedPaths = [NSMutableSet set];
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        [selectedPaths addObject:[entry path]];
    }

    [entries release];
    entries = [AFEntriesWithLocalizedNames([listing entries], [listing path]) retain];
    freeBytes = [listing freeBytes];
    [listView reloadData];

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
    [iconView selectEntriesWithPaths:selectedPaths];

    if (![listing succeeded]) {
        [statusField setStringValue:AFLocalized(@"The folder can't be opened.")];
        return;
    }
    [self updateStatus];
}

- (void)updateStatus
{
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

// ウインドウが手前に来たら読み直す（他のアプリで増えた・消えたファイルを反映する）。
// フォルダの変更監視（kqueue）を入れるまでの簡易的な方法。
- (void)windowDidBecomeMain:(NSNotification *)note
{
    if (currentPath != nil && !loading && viewMode != AFViewModeColumn) {
        [self reloadCurrentFolder];
    }
}

- (void)windowWillClose:(NSNotification *)note
{
    windowClosed = YES;
    [columnView invalidate];
}

- (void)columnViewDidChange:(AFColumnViewController *)aColumnView
{
    [self updateStatus];
}

// ---------------------------------------------------------------------------
// 表示モード

- (void)setViewMode:(int)mode
{
    if (mode != AFViewModeIcon && mode != AFViewModeList && mode != AFViewModeColumn) {
        mode = AFViewModeList;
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
        }
        [[columnView view] setFrame:[contentContainer bounds]];
        [columnView setRootPath:currentPath];
        newView = [columnView view];
        responder = newView;
    } else if (mode == AFViewModeIcon) {
        [iconScrollView setFrame:[contentContainer bounds]];
        newView = iconScrollView;
        responder = iconView;
        [self reloadCurrentFolder];
    } else {
        [listScrollView setFrame:[contentContainer bounds]];
        newView = listScrollView;
        responder = listView;
        [self reloadCurrentFolder];
    }

    // 入れ物の中身を入れ替える
    NSArray *old = [[[contentContainer subviews] copy] autorelease];
    NSEnumerator *e = [old objectEnumerator];
    NSView *view;
    while ((view = [e nextObject]) != nil) {
        if (view != newView) [view removeFromSuperview];
    }
    if ([newView superview] != contentContainer) {
        [contentContainer addSubview:newView];
    }
    [[self window] makeFirstResponder:responder];
    [self updateStatus];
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
    if (action == @selector(goBack:)) return historyIndex > 0;
    if (action == @selector(goForward:)) return historyIndex < (int)[history count] - 1;
    if (action == @selector(goToEnclosingFolder:)) return ![currentPath isEqualToString:@"/"];
    if (action == @selector(openSelection:)) return [[self selectedEntries] count] > 0;
    if (action == @selector(selectViewMode:)) {
        [item setState:([item tag] == viewMode ? NSOnState : NSOffState)];
        return YES;
    }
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

- (void)tableView:(NSTableView *)tableView willDisplayCell:(id)cell
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    if ([[column identifier] isEqualToString:@"name"]) {
        // アイコンは画面に出る行の分だけ、ここで初めて取得する
        [(AFIconTextCell *)cell setIcon:[[entries objectAtIndex:row] icon]];
    }
}

@end
