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

@interface AFBrowserWindowController (SearchPrivate)
- (void)setViewMode:(int)mode;
- (void)updateTitleForPath:(NSString *)path;
- (NSArray *)selectedEntries;
- (NSString *)targetFolder;
- (void)iconsLoaded:(AFIconLoadRequest *)request;
- (NSRect)mainViewFrame;
- (void)runSearch;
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

    scopeBar = [[AFScopeBarView alloc] initWithFrame:NSMakeRect(0, 0, 400, 27)];
    [scopeBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];

    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(8, 6, 44, 15)] autorelease];
    [label setStringValue:AFLocalized(@"Search:")];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:[NSFont boldSystemFontOfSize:11]];
    [label sizeToFit];
    [scopeBar addSubview:label];

    scopeControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(NSMaxX([label frame]) + 6, 3, 200, 20)];
    [[scopeControl cell] setControlSize:NSSmallControlSize];
    [scopeControl setFont:[NSFont systemFontOfSize:11]];
    [scopeControl setSegmentCount:2];
    [scopeControl setLabel:AFLocalized(@"This Mac") forSegment:0];
    [scopeControl setLabel:@"" forSegment:1];
    [scopeControl setTarget:self];
    [scopeControl setAction:@selector(searchOptionsChanged:)];
    [scopeBar addSubview:scopeControl];

    searchKindControl = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 3, 150, 20)];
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

    searchSpinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(370, 6, 16, 16)];
    [searchSpinner setStyle:NSProgressIndicatorSpinningStyle];
    [searchSpinner setControlSize:NSSmallControlSize];
    [searchSpinner setDisplayedWhenStopped:NO];
    [searchSpinner setAutoresizingMask:NSViewMinXMargin];
    [scopeBar addSubview:searchSpinner];
}

- (IBAction)find:(id)sender
{
    [[self window] makeFirstResponder:searchField];
    [[searchField currentEditor] selectAll:nil];
}

// ---------------------------------------------------------------------------

// パスの文字列だけで、NAS 上かを決める（ディスクには触らない）
static BOOL AFPathIsOnNetworkVolume(NSString *path)
{
    NSArray *parts = [path pathComponents];
    if ([parts count] < 3 || ![[parts objectAtIndex:1] isEqualToString:@"Volumes"]) return NO;
    NSString *root = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, 3)]];
    return AFVolumeDisplayName(root) != nil;
}

- (void)layoutScopeBar
{
    // 「このMac」「“フォルダ”」の右に「内容」「ファイル名」
    [scopeControl sizeToFit];
    NSRect kind = [searchKindControl frame];
    kind.origin.x = NSMaxX([scopeControl frame]) + 16;
    [searchKindControl setFrame:kind];
    [scopeBar setNeedsDisplay:YES];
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
