// AFColumnViewController.m

#import "AFColumnViewController.h"
#import "AFDirectoryLoader.h"
#import "AFFileEntry.h"

@interface AFColumnViewController (Private)
- (NSString *)pathForColumn:(NSInteger)column;
- (void)startLoadingPath:(NSString *)path;
@end

@implementation AFColumnViewController

- (id)initWithFrame:(NSRect)frame
{
    self = [super init];
    if (self) {
        listings = [[NSMutableDictionary alloc] init];
        freeBytesByPath = [[NSMutableDictionary alloc] init];
        pendingPaths = [[NSMutableSet alloc] init];

        browser = [[NSBrowser alloc] initWithFrame:frame];
        [browser setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [browser setTitled:NO];
        [browser setHasHorizontalScroller:YES];
        [browser setSeparatesColumns:YES];
        [browser setAllowsMultipleSelection:YES];
        [browser setAllowsEmptySelection:YES];
        [browser setMinColumnWidth:180];
        [browser setMaxVisibleColumns:8];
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

- (void)invalidate
{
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

- (void)refreshFolder:(NSString *)path
{
    if ([listings objectForKey:path] == nil) return;   // 表示していないフォルダ
    [listings removeObjectForKey:path];
    [self startLoadingPath:path];
}

- (void)reload
{
    if (rootPath == nil) return;
    // 今の選択を覚えておき、読み直したあとで同じ場所まで開き直す
    NSString *selectedPath = [browser path];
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
            if (entry != nil && [cell image] != [entry icon]) [cell setImage:[entry icon]];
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
    [cell setImage:[entry icon]];
    [cell setFont:[NSFont systemFontOfSize:12.0]];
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
