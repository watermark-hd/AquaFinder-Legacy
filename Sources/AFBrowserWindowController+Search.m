// AFBrowserWindowController+Search.m
// ウインドウの検索（⌘F）。Snow Leopard と同じく、ツールバーの右の検索欄に入力すると
// そのウインドウが検索結果の表示に変わり、一覧の上に「検索: このMac “フォルダ”」の帯が出る。
// 探し方（Spotlight か、自前でたどるか）は AFSearch.m

#import "AFBrowserWindowController.h"
#import "AFSearch.h"
#import "AFFileEntry.h"
#import "AFFormatters.h"
#import "AFIconView.h"
#import "AFSidebarController.h"

// 検索の範囲を選ぶ帯（薄い灰色、下に線）
@interface AFScopeBarView : NSView
@end

@implementation AFScopeBarView
- (void)drawRect:(NSRect)rect
{
    // macOS 14 以降は rect が自分の外まで広がることがある（はみ出して一覧を塗りつぶさないように）
    [[NSColor colorWithCalibratedWhite:0.91 alpha:1.0] set];
    NSRectFill(NSIntersectionRect(rect, [self bounds]));
    [[NSColor colorWithCalibratedWhite:0.68 alpha:1.0] set];
    NSRectFill(NSMakeRect(0, 0, NSWidth([self bounds]), 1));
}
@end

// 下で定義する部品（gcc 4.0 は使う前に宣言が要る）
static NSPopUpButton *AFMakeSearchPopup(NSArray *titles, NSRect frame, id target);
static NSTextField *AFMakeSearchLabel(NSString *text, NSPoint origin, BOOL bold);

static const NSInteger kKindLabelTag = 101;   // 帯の「種類:」「最終変更日:」の文字（layoutScopeBar で探す）
static const NSInteger kDateLabelTag = 102;
static const CGFloat kDefaultMinWidth = 480;  // 検索していないときのウインドウの最小の大きさ
static const CGFloat kDefaultMinHeight = 260; // （initWithPath: と同じ値）

// ツールバーのボタンが「≫」に隠れ始める幅（縮めていて初めて隠れたときに覚える。0 = まだ分からない）。
// macOS 11 以降はタイトルとボタンが同じ行に並ぶので、細くすると隠れる。値は OS で変わるので決め打ちしない
static CGFloat gToolbarMinWidth = 0;
static BOOL gFixingToolbarOverflow = NO;

@interface AFBrowserWindowController (SearchPrivate)
- (void)setViewMode:(int)mode;
- (void)updateTitleForPath:(NSString *)path;
- (NSArray *)selectedEntries;
- (NSString *)targetFolder;
- (void)iconsLoaded:(AFIconLoadRequest *)request;
- (NSRect)mainViewFrame;
- (void)runSearch;
- (void)updateSearchMinSize;
@end

@interface NSWindow (AFToolbarStyle)
- (NSInteger)toolbarStyle;   // macOS 11 以降（あるかどうかを調べるだけ）
@end

@implementation AFBrowserWindowController (Search)

- (NSSearchField *)searchField
{
    return searchField;
}

- (BOOL)isSearching
{
    return searching;
}

- (void)buildSearchUI
{
    searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(0, 0, 180, 22)];
    [[searchField cell] setPlaceholderString:AFLocalized(@"Search")];
    [[searchField cell] setSendsWholeSearchString:NO];   // 入力の切れ目ごとに探し直す
    [searchField setTarget:self];
    [searchField setAction:@selector(searchFieldChanged:)];

    // 2段: 上は「検索: このMac “フォルダ” ｜ 内容 ファイル名」、下は「種類 ▾ 最終変更日 ▾」。
    // 1段だと、画面が狭く文字の大きい iBook ではウインドウの最小の幅が広くなりすぎた。並べるのは layoutScopeBar
    scopeBar = [[AFScopeBarView alloc] initWithFrame:NSMakeRect(0, 0, 400, 50)];
    [scopeBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];

    NSTextField *label = AFMakeSearchLabel(AFLocalized(@"Search:"), NSMakePoint(8, 29), YES);
    [scopeBar addSubview:label];

    scopeControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(NSMaxX([label frame]) + 6, 26, 200, 20)];
    [[scopeControl cell] setControlSize:NSSmallControlSize];
    [scopeControl setFont:[NSFont systemFontOfSize:11]];
    [scopeControl setSegmentCount:2];
    [scopeControl setLabel:AFLocalized(@"This Mac") forSegment:0];
    [scopeControl setLabel:@"" forSegment:1];
    [scopeControl setTarget:self];
    [scopeControl setAction:@selector(searchOptionsChanged:)];
    [scopeBar addSubview:scopeControl];

    searchKindControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 26, 150, 20)];
    [[searchKindControl cell] setControlSize:NSSmallControlSize];
    [searchKindControl setFont:[NSFont systemFontOfSize:11]];
    [searchKindControl setSegmentCount:2];
    [searchKindControl setLabel:AFLocalized(@"Contents") forSegment:0];
    [searchKindControl setLabel:AFLocalized(@"File Name") forSegment:1];
    [searchKindControl sizeToFit];
    [searchKindControl setSelectedSegment:0];
    [searchKindControl setTarget:self];
    [searchKindControl setAction:@selector(searchOptionsChanged:)];
    [scopeBar addSubview:searchKindControl];

    NSTextField *kindLabel = AFMakeSearchLabel(AFLocalized(@"Kind:"), NSMakePoint(0, 6), NO);
    [kindLabel setTag:kKindLabelTag];
    [scopeBar addSubview:kindLabel];
    searchKindPopup = AFMakeSearchPopup([NSArray arrayWithObjects:@"Any", @"Applications", @"Documents",
                                         @"Folders", @"Images", @"Movies", @"Music", @"PDF", @"Text", nil],
                                        NSMakeRect(0, 2, 120, 22), self);
    [scopeBar addSubview:searchKindPopup];
    NSTextField *dateLabel = AFMakeSearchLabel(AFLocalized(@"Last Modified:"), NSMakePoint(0, 6), NO);
    [dateLabel setTag:kDateLabelTag];
    [scopeBar addSubview:dateLabel];
    searchDatePopup = AFMakeSearchPopup([NSArray arrayWithObjects:@"Any Time", @"Today", @"Since Yesterday",
                                         @"Past Week", @"Past Month", @"This Year", nil],
                                        NSMakeRect(0, 2, 120, 22), self);
    [scopeBar addSubview:searchDatePopup];

    searchSpinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 29, 16, 16)];
    [searchSpinner setStyle:NSProgressIndicatorSpinningStyle];
    [searchSpinner setControlSize:NSSmallControlSize];
    [searchSpinner setDisplayedWhenStopped:NO];
    [scopeBar addSubview:searchSpinner];
}

- (IBAction)find:(id)sender
{
    [[self window] makeFirstResponder:searchField];
    [[searchField currentEditor] selectAll:nil];
}

// ---------------------------------------------------------------------------

// 帯の小さなポップアップ（tag で値を持つ。representedObject は Tiger で使えないので）
static NSPopUpButton *AFMakeSearchPopup(NSArray *titles, NSRect frame, id target)
{
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:frame pullsDown:NO];
    [[popup cell] setControlSize:NSSmallControlSize];
    [popup setFont:[NSFont systemFontOfSize:11]];
    NSUInteger i;
    for (i = 0; i < [titles count]; i++) {
        [popup addItemWithTitle:AFLocalized([titles objectAtIndex:i])];
        [[popup lastItem] setTag:(NSInteger)i];
    }
    [popup sizeToFit];
    [popup setTarget:target];
    [popup setAction:@selector(searchOptionsChanged:)];
    return popup;
}

static NSTextField *AFMakeSearchLabel(NSString *text, NSPoint origin, BOOL bold)
{
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(origin.x, origin.y, 60, 15)] autorelease];
    [label setStringValue:text];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:(bold ? [NSFont boldSystemFontOfSize:11] : [NSFont systemFontOfSize:11])];
    [label sizeToFit];
    return label;
}

// 最終変更日のポップアップの tag から、いつより後か（0 は「いつでも」で nil）
static NSDate *AFSearchSinceDate(NSInteger tag)
{
    if (tag <= 0) return nil;
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *today = [calendar components:(NSYearCalendarUnit | NSMonthCalendarUnit | NSDayCalendarUnit)
                                          fromDate:[NSDate date]];
    NSDateComponents *c = [[[NSDateComponents alloc] init] autorelease];
    [c setYear:[today year]];
    [c setMonth:[today month]];
    [c setDay:[today day]];
    switch (tag) {
        case 1: break;                                  // 今日
        case 2: [c setDay:[today day] - 1]; break;      // 昨日から
        case 3: [c setDay:[today day] - 6]; break;      // 過去1週間
        case 4: [c setMonth:[today month] - 1]; break;  // 過去1か月
        case 5: [c setMonth:1]; [c setDay:1]; break;    // 今年
        default: return nil;
    }
    return [calendar dateFromComponents:c];   // 日や月が 0 以下でも前の月・年に繰り下がる
}

// パスの文字列だけで、NAS 上かを決める（ディスクには触らない）
static BOOL AFPathIsOnNetworkVolume(NSString *path)
{
    NSArray *parts = [path pathComponents];
    if ([parts count] < 3 || ![[parts objectAtIndex:1] isEqualToString:@"Volumes"]) return NO;
    NSString *root = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]];
    return AFVolumeDisplayName(root) != nil;
}

// view の左端を x に置いて、右端（＋間隔）を返す
static CGFloat AFPlaceAt(NSView *view, CGFloat x, CGFloat gap)
{
    NSRect frame = [view frame];
    frame.origin.x = x;
    [view setFrame:frame];
    return NSMaxX(frame) + gap;
}

- (void)layoutScopeBar
{
    // 上の段
    [scopeControl sizeToFit];
    CGFloat x = AFPlaceAt(scopeControl, NSMinX([scopeControl frame]), 14);
    x = AFPlaceAt(searchKindControl, x, 8);
    CGFloat top = AFPlaceAt(searchSpinner, x, 8);
    // 下の段（「種類:」を「検索:」の左端にそろえる）
    x = AFPlaceAt([scopeBar viewWithTag:kKindLabelTag], 8, 2);
    x = AFPlaceAt(searchKindPopup, x, 10);
    x = AFPlaceAt([scopeBar viewWithTag:kDateLabelTag], x, 2);
    CGFloat bottom = AFPlaceAt(searchDatePopup, x, 8);
    scopeBarWidth = (top > bottom) ? top : bottom;   // 長いほうの段が切れない幅
    [scopeBar setNeedsDisplay:YES];
    [self updateSearchMinSize];
}

// 検索中は、帯の文字が切れる手前でウインドウの縮小を止める
- (void)updateSearchMinSize
{
    NSWindow *window = [self window];
    // [window minSize] を読んで設定し直すと、ツールバーの分だけ高さが増えていく
    // （読むと枠込みの値が返る）。その結果ウインドウが縦に伸び続けたので、決まった値から作る
    NSSize minSize = NSMakeSize(kDefaultMinWidth, kDefaultMinHeight);
    if (gToolbarMinWidth > minSize.width) minSize.width = gToolbarMinWidth;
    if (searching) {
        CGFloat needed = NSMinX([contentContainer frame]) + scopeBarWidth;
        if (needed > minSize.width) minSize.width = ceil(needed);
    }
    [window setMinSize:minSize];
    // 今のウインドウがそれより狭ければ広げる
    NSRect frame = [window frame];
    if (NSWidth(frame) < minSize.width) {
        frame.size.width = minSize.width;
        [window setFrame:frame display:YES animate:NO];
    }
}

// ウインドウの大きさが変わったとき（AFBrowserWindowController.m の windowDidResize: から）。
// ツールバーのボタンが「≫」に隠れたら、隠れない幅まで戻して、それ以上縮められないようにする
- (void)checkToolbarOverflow
{
    NSWindow *window = [self window];
    NSToolbar *toolbar = [window toolbar];
    if (gFixingToolbarOverflow || toolbar == nil || ![toolbar isVisible]) return;
    // タイトルがツールバーの上の別の行にある OS（Tiger〜10.15）では起きないので何もしない
    if (![window respondsToSelector:@selector(toolbarStyle)]) return;

    // 別のウインドウで覚えた幅を、このウインドウにも
    if (gToolbarMinWidth > 0 && [window minSize].width < gToolbarMinWidth) [self updateSearchMinSize];

    NSUInteger all = [[toolbar items] count];
    if ([[toolbar visibleItems] count] >= all) return;
    gFixingToolbarOverflow = YES;
    NSRect frame = [window frame];
    NSRect original = frame;
    int i;
    for (i = 0; i < 80 && [[toolbar visibleItems] count] < all; i++) {
        frame.size.width += 1;
        [window setFrame:frame display:NO];
    }
    if ([[toolbar visibleItems] count] >= all) {
        if (NSWidth(frame) > gToolbarMinWidth) gToolbarMinWidth = NSWidth(frame);
        [self updateSearchMinSize];
    } else {
        [window setFrame:original display:NO];   // 幅のせいではなかった。元に戻す
    }
    [window display];
    gFixingToolbarOverflow = NO;
}

// サイドバーの幅を広げられる限度（検索中は、右の帯が切れない所まで）
- (CGFloat)maxSidebarWidthForSplitWidth:(CGFloat)width divider:(CGFloat)divider
{
    if (!searching) return 320.0;
    CGFloat limit = width - divider - scopeBarWidth;
    return limit < 320.0 ? limit : 320.0;
}

- (void)beginSearch
{
    [searchFolder release];
    searchFolder = [[self targetFolder] copy];
    searchFolderIsNetwork = AFPathIsOnNetworkVolume(searchFolder);
    viewModeBeforeSearch = viewMode;
    // 結果はリスト表示で出す（カラム表示では出せない）。検索中の印を付ける前に切り替える
    if (viewMode == AFViewModeColumn) [self setViewMode:AFViewModeList];
    searching = YES;
    [displayedPath release];
    displayedPath = nil;

    NSString *folderName = AFVolumeDisplayName(searchFolder);
    if (folderName == nil) folderName = [[NSFileManager defaultManager] displayNameAtPath:searchFolder];
    // 長い名前は縮める（帯の幅、つまりウインドウの最小の幅が広がりすぎないように）
    if ([folderName length] > 18) {
        unichar ellipsis = 0x2026;
        folderName = [[folderName substringToIndex:17]
                      stringByAppendingString:[NSString stringWithCharacters:&ellipsis length:1]];
    }
    [scopeControl setLabel:[NSString stringWithFormat:AFLocalized(@"\"%@\""), folderName] forSegment:1];
    // NAS や外付けのディスクにいるときは、そのフォルダの中を探す（「このMac」には入らないので）
    [scopeControl setSelectedSegment:([searchFolder hasPrefix:@"/Volumes/"] ? 1 : 0)];
    [self layoutScopeBar];

    [viewModeControl setEnabled:NO forSegment:AFViewModeColumn];

    // 一覧の上に帯を出す
    NSRect bounds = [contentContainer bounds];
    CGFloat barHeight = NSHeight([scopeBar frame]);
    [scopeBar setFrame:NSMakeRect(0, NSHeight(bounds) - barHeight, NSWidth(bounds), barHeight)];
    [contentContainer addSubview:scopeBar];
    [listScrollView setFrame:[self mainViewFrame]];
    [iconScrollView setFrame:[self mainViewFrame]];
}

// 検索を終えて、元の表示モードで今のフォルダを出し直す
- (void)endSearch
{
    if (!searching) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(runSearch) object:nil];
    [searchOperation cancel];
    [searchOperation release];
    searchOperation = nil;
    [searchSpinner stopAnimation:nil];
    searching = NO;
    [searchField setStringValue:@""];
    [scopeBar removeFromSuperview];
    [listScrollView setFrame:[contentContainer bounds]];
    [iconScrollView setFrame:[contentContainer bounds]];
    [viewModeControl setEnabled:YES forSegment:AFViewModeColumn];
    [self updateSearchMinSize];
    [self updateTitleForPath:currentPath];
    [self setViewMode:viewModeBeforeSearch];   // ここで今のフォルダも読み直す
}

- (void)searchFieldChanged:(id)sender
{
    NSString *text = [[searchField stringValue]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text length] == 0) {
        [self endSearch];
        return;
    }
    if (!searching) [self beginSearch];
    // 入力中は少し待ってから探す（NAS をたどる検索を1文字ごとにやり直さない）
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(runSearch) object:nil];
    [self performSelector:@selector(runSearch) withObject:nil afterDelay:(searchFolderIsNetwork ? 0.5 : 0.2)];
}

- (void)searchOptionsChanged:(id)sender
{
    if (searching) [self runSearch];
}

- (void)runSearch
{
    NSString *text = [[searchField stringValue]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text length] == 0) return;

    [searchOperation cancel];
    [searchOperation release];
    searchOperation = nil;

    NSString *scope = ([scopeControl selectedSegment] == 1) ? searchFolder : nil;
    BOOL network = (scope != nil && searchFolderIsNetwork);
    // NAS は中身の文字では探せない（名前だけ）
    [searchKindControl setEnabled:!network forSegment:0];
    BOOL contents = !network && [searchKindControl selectedSegment] == 0;

    [iconRequest cancel];
    [iconRequest release];
    iconRequest = nil;
    [entries release];
    entries = [[NSArray alloc] init];
    [listView reloadData];
    [iconView setEntries:entries];
    [[self window] setTitle:[NSString stringWithFormat:AFLocalized(@"Searching \"%@\""), text]];

    searchOperation = [[AFSearchOperation searchFor:text inFolder:scope contents:contents folderIsNetwork:network
                                               kind:(int)[searchKindPopup selectedTag]
                                      modifiedSince:AFSearchSinceDate([searchDatePopup selectedTag])
                                             target:self resultsSelector:@selector(searchFound:)
                                   finishedSelector:@selector(searchDone)] retain];
    if (![searchOperation isFinished]) [searchSpinner startAnimation:nil];
    [self updateSearchStatus];
}

// 見つかったものを一覧に足す（選択は保つ）
- (void)searchFound:(NSArray *)found
{
    if (!searching || windowClosed) return;
    NSMutableSet *selectedPaths = [NSMutableSet set];
    NSEnumerator *e = [[self selectedEntries] objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) [selectedPaths addObject:[entry path]];

    NSArray *merged = AFSortEntries([entries arrayByAddingObjectsFromArray:found], sortKey, sortAscending);
    [entries release];
    entries = [merged retain];
    [listView reloadData];
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    NSUInteger i, count = [entries count];
    for (i = 0; i < count && [selectedPaths count] > 0; i++) {
        if ([selectedPaths containsObject:[[entries objectAtIndex:i] path]]) [rows addIndex:i];
    }
    [listView selectRowIndexes:rows byExtendingSelection:NO];
    [iconView setEntries:entries];
    [iconView selectEntriesWithPaths:selectedPaths];

    // 本物のアイコン（ローカルのものだけ）
    [iconRequest cancel];
    [iconRequest release];
    iconRequest = [AFLoadIconsInBackground(entries, self, @selector(iconsLoaded:)) retain];
    [self updateSearchStatus];
}

- (void)searchDone
{
    [searchSpinner stopAnimation:nil];
    [self updateSearchStatus];
}

// ステータスバー: 件数と、1つ選んでいればその場所（検索結果はいろいろなフォルダにあるので）
- (void)updateSearchStatus
{
    NSUInteger count = [entries count];
    BOOL running = (searchOperation != nil && ![searchOperation isFinished]);
    NSString *text = running ? [NSString stringWithFormat:AFLocalized(@"Searching... %lu items"), (unsigned long)count]
                             : [NSString stringWithFormat:AFLocalized(@"%lu items found"), (unsigned long)count];
    if ([searchOperation isLimited]) text = [text stringByAppendingString:AFLocalized(@" (limit reached)")];
    NSArray *selected = [self selectedEntries];
    if ([selected count] == 1) {
        NSString *where = [[[[selected objectAtIndex:0] path] stringByDeletingLastPathComponent]
                           stringByAbbreviatingWithTildeInPath];
        // gcc 4.0 は @"" の中の記号を扱えないので、ダッシュは文字コードから作る
        unichar dash = 0x2014;
        text = [NSString stringWithFormat:@"%@  %@  %@", text, [NSString stringWithCharacters:&dash length:1], where];
    }
    [statusField setStringValue:text];
}

@end
