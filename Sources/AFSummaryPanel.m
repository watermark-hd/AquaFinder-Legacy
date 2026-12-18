// AFSummaryPanel.m

#import "AFSummaryPanel.h"
#import "AFFileEntry.h"
#import "AFFormatters.h"
#import "AFMenus.h"   // AFLabelPickerView
#import "AFInfoPanelController.h"   // AFFolderContentsChangedNotification
#include <sys/stat.h>
#include <sys/attr.h>
#include <unistd.h>   // getattrlist（10.4 ではここで宣言されている）
#include <fts.h>
#include <string.h>

NSString *const AFLabelsChangedNotification = @"AFLabelsChanged";

static const CGFloat kPanelWidth = 300.0;
static NSMutableArray *gSummaryPanels = nil;        // 開いている概要パネル（閉じるまで持っておく）
static AFSummaryPanelController *gInspector = nil;  // インスペクタ（アプリに1枚）

// ---------------------------------------------------------------------------

@interface AFSummaryFlippedView : NSView
@end
@implementation AFSummaryFlippedView
- (BOOL)isFlipped { return YES; }
@end

static NSTextField *AFSummaryLabel(NSView *parent, NSRect frame, NSString *text, NSFont *font,
                                   NSTextAlignment alignment, NSColor *color)
{
    NSTextField *label = [[NSTextField alloc] initWithFrame:frame];
    [label setStringValue:(text != nil ? text : @"")];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:font];
    [label setAlignment:alignment];
    [label setTextColor:color];
    [[label cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    [parent addSubview:label];
    return label;   // 呼び出し側が持つ（retain 済み）
}

static void AFSummarySeparator(NSView *parent, CGFloat y)
{
    NSBox *line = [[[NSBox alloc] initWithFrame:NSMakeRect(14, y, kPanelWidth - 28, 1)] autorelease];
    [line setBoxType:NSBoxSeparator];
    [parent addSubview:line];
}

// 複数の項目のアイコン: 3つまで少しずつずらして重ねる
static NSImage *AFStackedIcon(NSArray *entries)
{
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(32, 32)] autorelease];
    NSUInteger count = [entries count] < 3 ? [entries count] : 3;
    [image lockFocus];
    NSInteger i;
    for (i = (NSInteger)count - 1; i >= 0; i--) {
        NSImage *icon = [[entries objectAtIndex:i] largeIcon];
        NSRect r = NSMakeRect(i * 4, 8 - i * 4, 24, 24);
        [icon drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
    }
    [image unlockFocus];
    return image;
}

@interface AFSummaryPanelController (Private)
- (id)initAsInspector:(BOOL)inspector;
- (void)buildUI;
- (void)setEntries:(NSArray *)newEntries;
@end

@implementation AFSummaryPanelController

+ (void)showSummaryForEntries:(NSArray *)someEntries
{
    if ([someEntries count] == 0) return;
    if (gSummaryPanels == nil) gSummaryPanels = [[NSMutableArray alloc] init];
    AFSummaryPanelController *controller = [[[AFSummaryPanelController alloc] initAsInspector:NO] autorelease];
    [gSummaryPanels addObject:controller];
    NSWindow *window = [controller window];
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    CGFloat offset = 24.0 * (([gSummaryPanels count] - 1) % 8);
    [window setFrameTopLeftPoint:NSMakePoint(NSMinX(screen) + 60 + offset, NSMaxY(screen) - 60 - offset)];
    [controller setEntries:someEntries];
    [controller showWindow:nil];
}

+ (AFSummaryPanelController *)inspector
{
    if (gInspector == nil) {
        gInspector = [[AFSummaryPanelController alloc] initAsInspector:YES];
        NSRect screen = [[NSScreen mainScreen] visibleFrame];
        if (![[gInspector window] setFrameUsingName:@"AFInspector"]) {
            [[gInspector window] setFrameTopLeftPoint:NSMakePoint(NSMaxX(screen) - kPanelWidth - 30, NSMaxY(screen) - 40)];
        }
        [[gInspector window] setFrameAutosaveName:@"AFInspector"];
    }
    return gInspector;
}

+ (void)toggleInspector
{
    AFSummaryPanelController *inspector = [self inspector];
    if ([[inspector window] isVisible]) {
        [[inspector window] orderOut:nil];
    } else {
        inspector->closed = NO;
        [[inspector window] orderFront:nil];
    }
}

+ (BOOL)isInspectorVisible
{
    return gInspector != nil && [[gInspector window] isVisible];
}

+ (void)inspectorShowEntries:(NSArray *)someEntries
{
    if (![self isInspectorVisible] || [someEntries count] == 0) return;
    // 同じ項目のままなら何もしない（キーで選択を動かすたびに計算し直さない）
    if ([someEntries isEqualToArray:gInspector->entries]) return;
    [gInspector setEntries:someEntries];
}

- (id)initAsInspector:(BOOL)inspector
{
    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask | NSUtilityWindowMask;
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kPanelWidth, 300)
                                                styleMask:style backing:NSBackingStoreBuffered defer:NO];
    [panel setReleasedWhenClosed:NO];
    [panel setHidesOnDeactivate:inspector];
    [panel setFloatingPanel:inspector];
    [panel setBecomesKeyOnlyIfNeeded:YES];
    self = [super initWithWindow:panel];
    [panel release];
    if (self) {
        isInspector = inspector;
        entries = [[NSArray alloc] init];
        [panel setDelegate:(id)self];
        [self buildUI];
    }
    return self;
}

- (void)dealloc
{
    [entries release];
    [iconView release];
    [titleLabel release];
    [headerSizeLabel release];
    [headerDateLabel release];
    [kindValue release];
    [sizeValue release];
    [whereValue release];
    [createdValue release];
    [modifiedValue release];
    [labelPicker release];
    [super dealloc];
}

- (void)windowWillClose:(NSNotification *)note
{
    closed = YES;       // 裏で計算中の合計サイズは、この印を見て途中でやめる
    generation++;
    if (!isInspector) {
        [[self retain] autorelease];
        [gSummaryPanels removeObject:self];
    }
}

// ---------------------------------------------------------------------------

- (void)buildUI
{
    NSFont *small = [NSFont systemFontOfSize:11];
    NSFont *smallBold = [NSFont boldSystemFontOfSize:11];
    NSColor *black = [NSColor blackColor];
    NSColor *grey = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];

    AFSummaryFlippedView *content = [[[AFSummaryFlippedView alloc]
                                      initWithFrame:NSMakeRect(0, 0, kPanelWidth, 300)] autorelease];
    CGFloat y = 12;

    iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(14, y, 32, 32)];
    [iconView setImageScaling:NSScaleProportionally];
    [content addSubview:iconView];
    titleLabel = AFSummaryLabel(content, NSMakeRect(54, y - 1, kPanelWidth - 68, 17), @"",
                                [NSFont boldSystemFontOfSize:13], NSLeftTextAlignment, black);
    headerSizeLabel = AFSummaryLabel(content, NSMakeRect(54, y + 16, kPanelWidth - 68, 14), @"", small,
                                     NSLeftTextAlignment, grey);
    headerDateLabel = AFSummaryLabel(content, NSMakeRect(54, y + 30, kPanelWidth - 68, 14), @"", small,
                                     NSLeftTextAlignment, grey);
    y += 54;
    AFSummarySeparator(content, y);
    y += 8;

    [AFSummaryLabel(content, NSMakeRect(14, y, 200, 15), AFLocalized(@"General:"), smallBold,
                    NSLeftTextAlignment, black) release];
    y += 20;
    NSArray *rowTitles = [NSArray arrayWithObjects:AFLocalized(@"Kind:"), AFLocalized(@"Size:"),
                          AFLocalized(@"Where:"), AFLocalized(@"Created:"), AFLocalized(@"Modified:"), nil];
    NSTextField **rowValues[5] = { &kindValue, &sizeValue, &whereValue, &createdValue, &modifiedValue };
    int i;
    for (i = 0; i < 5; i++) {
        [AFSummaryLabel(content, NSMakeRect(14, y, 72, 15), [rowTitles objectAtIndex:i], small,
                        NSRightTextAlignment, grey) release];
        *rowValues[i] = AFSummaryLabel(content, NSMakeRect(92, y, kPanelWidth - 106, 15), @"", small,
                                       NSLeftTextAlignment, black);
        y += 18;
    }
    [[whereValue cell] setLineBreakMode:NSLineBreakByTruncatingHead];

    // ラベル（押すと、表示している項目すべてに付ける）
    [AFSummaryLabel(content, NSMakeRect(14, y + 2, 72, 15), AFLocalized(@"Label:"), small,
                    NSRightTextAlignment, grey) release];
    labelPicker = [[AFLabelPickerView alloc] initWithFrame:NSMakeRect(90, y, 164, 18)];
    [labelPicker setTarget:self action:@selector(labelPicked:)];
    [content addSubview:labelPicker];
    y += 30;

    [content setFrameSize:NSMakeSize(kPanelWidth, y)];
    [[self window] setContentView:content];
    [[self window] setContentSize:NSMakeSize(kPanelWidth, y)];
}

- (void)setEntries:(NSArray *)newEntries
{
    [entries release];
    entries = [newEntries copy];
    generation++;
    closed = NO;

    NSUInteger count = [entries count];
    AFFileEntry *first = [entries objectAtIndex:0];
    NSString *calculating = AFLocalized(@"Calculating...");

    // 見出し
    NSString *title;
    if (count == 1) {
        title = [first name];
        NSImage *icon = [[[first largeIcon] copy] autorelease];
        AFSetImageSize(icon, NSMakeSize(32, 32));
        [iconView setImage:icon];
    } else {
        title = [NSString stringWithFormat:AFLocalized(@"%lu items"), (unsigned long)count];
        [iconView setImage:AFStackedIcon(entries)];
    }
    [titleLabel setStringValue:title];
    [[self window] setTitle:(isInspector ? title : [NSString stringWithFormat:AFLocalized(@"%@ Info"), title])];
    [headerSizeLabel setStringValue:calculating];
    [headerDateLabel setStringValue:@""];

    // 種類: みな同じならその種類
    NSString *kind = [first kind];
    NSUInteger i;
    for (i = 1; i < count && kind != nil; i++) {
        if (![[(AFFileEntry *)[entries objectAtIndex:i] kind] isEqualToString:kind]) kind = nil;
    }
    [kindValue setStringValue:(kind != nil ? kind : AFLocalized(@"Multiple kinds"))];

    // 場所: みな同じフォルダならそこ
    NSString *where = [[first path] stringByDeletingLastPathComponent];
    for (i = 1; i < count && where != nil; i++) {
        if (![[[[entries objectAtIndex:i] path] stringByDeletingLastPathComponent] isEqualToString:where]) where = nil;
    }
    [whereValue setStringValue:(where != nil ? [where stringByAbbreviatingWithTildeInPath]
                                             : AFLocalized(@"Multiple locations"))];

    [sizeValue setStringValue:calculating];
    [createdValue setStringValue:(count == 1 ? calculating : @"--")];
    [modifiedValue setStringValue:(count == 1 && [first modificationDate] != nil
                                   ? AFFormatDate([first modificationDate]) : @"--")];

    // ラベル: みな同じならそれに印
    int label = [first labelIndex];
    for (i = 1; i < count; i++) {
        if ([[entries objectAtIndex:i] labelIndex] != label) { label = -1; break; }
    }
    [labelPicker setCurrentLabel:label];

    // 合計サイズ・作成日は裏で
    NSArray *request = [NSArray arrayWithObjects:[entries valueForKey:@"path"],
                        [NSNumber numberWithInt:generation], nil];
    [NSThread detachNewThreadSelector:@selector(calculateInBackground:) toTarget:self withObject:request];
}

// ---------------------------------------------------------------------------
// 裏のスレッド: 合計サイズと項目数（フォルダは中身もすべて）、1つなら日付も

- (void)calculateInBackground:(NSArray *)request
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *paths = [request objectAtIndex:0];
    int myGeneration = [[request objectAtIndex:1] intValue];
    unsigned long long total = 0;
    unsigned long items = 0;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];

    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil && generation == myGeneration) {
        const char *cpath = [path fileSystemRepresentation];
        struct stat st;
        if (lstat(cpath, &st) != 0) continue;
        if ([paths count] == 1) {
            [result setObject:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime] forKey:@"modified"];
            struct attrlist attrs;
            memset(&attrs, 0, sizeof(attrs));
            attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
            attrs.commonattr = ATTR_CMN_CRTIME;
#pragma pack(push, 4)
            struct { u_int32_t length; struct timespec created; } buffer;
#pragma pack(pop)
            if (getattrlist(cpath, &attrs, &buffer, sizeof(buffer), 0) == 0 && buffer.created.tv_sec > 0) {
                [result setObject:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)buffer.created.tv_sec]
                           forKey:@"created"];
            }
        }
        if (!S_ISDIR(st.st_mode)) {
            total += (unsigned long long)st.st_size;
            items++;
            continue;
        }
        char *roots[2] = { (char *)cpath, NULL };
        FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
        if (fts == NULL) continue;
        FTSENT *node;
        while ((node = fts_read(fts)) != NULL && generation == myGeneration) {
            if (node->fts_info == FTS_F || node->fts_info == FTS_SL) {
                total += (unsigned long long)node->fts_statp->st_size;
                items++;
            } else if (node->fts_info == FTS_D && node->fts_level > 0) {
                items++;
            }
        }
        fts_close(fts);
        if ([paths count] > 1) items++;   // 選んだフォルダそのものも数える
    }
    if (generation == myGeneration) {
        [result setObject:[NSNumber numberWithUnsignedLongLong:total] forKey:@"total"];
        [result setObject:[NSNumber numberWithUnsignedLong:items] forKey:@"items"];
        [result setObject:[NSNumber numberWithInt:myGeneration] forKey:@"generation"];
        [self performSelectorOnMainThread:@selector(calculated:) withObject:result waitUntilDone:NO];
    }
    [pool release];
}

- (void)calculated:(NSDictionary *)result
{
    if (closed || [[result objectForKey:@"generation"] intValue] != generation) return;
    unsigned long long total = [[result objectForKey:@"total"] unsignedLongLongValue];
    unsigned long items = [[result objectForKey:@"items"] unsignedLongValue];
    NSString *sizeText = AFFormatByteCount(total);
    BOOL singleFile = ([entries count] == 1 && ![[entries objectAtIndex:0] isDirectory]);
    if (singleFile) {
        [sizeValue setStringValue:[NSString stringWithFormat:AFLocalized(@"%@ (%llu bytes)"), sizeText, total]];
    } else {
        [sizeValue setStringValue:[NSString stringWithFormat:AFLocalized(@"%@ for %lu items"), sizeText, items]];
    }
    [headerSizeLabel setStringValue:sizeText];

    NSDate *created = [result objectForKey:@"created"];
    NSDate *modified = [result objectForKey:@"modified"];
    if ([entries count] == 1) {
        [createdValue setStringValue:(created != nil ? AFFormatDate(created) : @"--")];
        if (modified != nil) {
            [modifiedValue setStringValue:AFFormatDate(modified)];
            [headerDateLabel setStringValue:[NSString stringWithFormat:AFLocalized(@"Modified: %@"),
                                             AFFormatDate(modified)]];
        }
    }
}

// ---------------------------------------------------------------------------

- (void)labelPicked:(NSNumber *)number
{
    int label = [number intValue];
    BOOL failed = NO;
    NSEnumerator *e = [entries objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        if (AFWriteLabelAtPath([entry path], label)) {
            [entry setLabelIndex:label];
        } else {
            failed = YES;
        }
    }
    if (failed) NSBeep();   // NAS など、ラベルを付けられない場所
    [labelPicker setCurrentLabel:label];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFLabelsChangedNotification object:nil];
    // ラベルの付け替えはフォルダの監視では分からないので、表示しているウインドウに読み直してもらう
    NSSet *folders = [NSSet setWithArray:[[entries valueForKey:@"path"]
                                          valueForKey:@"stringByDeletingLastPathComponent"]];
    NSEnumerator *fe = [folders objectEnumerator];
    NSString *folder;
    while ((folder = [fe nextObject]) != nil) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AFFolderContentsChangedNotification object:folder];
    }
}

@end
