// AFInfoPanelController.m

#import "AFInfoPanelController.h"
#import "AFFileEntry.h"
#import "AFFileOperations.h"
#import "AFFormatters.h"
#import "AFSidebarController.h"
#import <CoreServices/CoreServices.h>
#include <sys/stat.h>
#include <sys/param.h>
#include <sys/mount.h>
#include <fts.h>
#include <pwd.h>
#include <grp.h>
#include <unistd.h>

NSString * const AFFolderContentsChangedNotification = @"AFFolderContentsChangedNotification";

static NSMutableDictionary *gOpenPanels = nil;   // パス → 開いているパネル
static const CGFloat kPanelWidth = 300.0;

// 上から下へ並べやすいよう、座標の向きを逆にしたビュー
@interface AFFlippedView : NSView
@end
@implementation AFFlippedView
- (BOOL)isFlipped { return YES; }
@end

// 簡易な「アクセス権」の3択（Finder と同じ）
enum { AFPermReadWrite = 0, AFPermReadOnly = 1, AFPermNoAccess = 2 };

static int AFPermissionChoice(unsigned int bits)
{
    if (bits & 02) return AFPermReadWrite;
    if (bits & 04) return AFPermReadOnly;
    return AFPermNoAccess;
}

static unsigned int AFPermissionBits(int choice, BOOL folder)
{
    switch (choice) {
        case AFPermReadWrite: return folder ? 07 : 06;
        case AFPermReadOnly:  return folder ? 05 : 04;
        default:              return 0;
    }
}

@interface AFInfoPanelController (Private)
- (id)initWithPath:(NSString *)aPath;
- (void)buildUI;
- (void)startLoading;
@end

@implementation AFInfoPanelController

+ (void)showInfoForPath:(NSString *)aPath
{
    if (gOpenPanels == nil) {
        gOpenPanels = [[NSMutableDictionary alloc] init];
    }
    AFInfoPanelController *existing = [gOpenPanels objectForKey:aPath];
    if (existing != nil) {
        [existing showWindow:nil];
        return;
    }
    AFInfoPanelController *controller = [[AFInfoPanelController alloc] initWithPath:aPath];
    [gOpenPanels setObject:controller forKey:aPath];
    [controller release];

    // 複数開くときは少しずつずらす
    NSWindow *window = [controller window];
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    CGFloat offset = 24.0 * (([gOpenPanels count] - 1) % 8);
    [window setFrameTopLeftPoint:NSMakePoint(NSMinX(screen) + 40 + offset, NSMaxY(screen) - 40 - offset)];
    [controller showWindow:nil];
}

- (id)initWithPath:(NSString *)aPath
{
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kPanelWidth, 400)
                                                styleMask:(NSTitledWindowMask | NSClosableWindowMask
                                                           | NSUtilityWindowMask)
                                                  backing:NSBackingStoreBuffered defer:NO];
    [panel setReleasedWhenClosed:NO];
    [panel setHidesOnDeactivate:NO];
    [panel setFloatingPanel:NO];
    self = [super initWithWindow:panel];
    [panel release];
    if (self) {
        path = [aPath copy];
        [panel setDelegate:(id)self];
        [panel setTitle:[NSString stringWithFormat:AFLocalized(@"%@ Info"), [path lastPathComponent]]];
        [self buildUI];
        [self startLoading];
    }
    return self;
}

- (void)dealloc
{
    [path release];
    [entry release];
    [iconView release];
    [nameLabel release];
    [headerSizeLabel release];
    [headerDateLabel release];
    [kindValue release];
    [sizeValue release];
    [whereValue release];
    [createdValue release];
    [modifiedValue release];
    [nameField release];
    [ownerLabel release];
    [groupLabel release];
    [ownerPopup release];
    [groupPopup release];
    [everyonePopup release];
    [super dealloc];
}

- (void)windowWillClose:(NSNotification *)note
{
    closed = YES;   // 裏で計算中のフォルダサイズは、この印を見て途中でやめる
    [[self retain] autorelease];
    [gOpenPanels removeObjectForKey:path];
}

// ---------------------------------------------------------------------------
// 画面の組み立て（上から順に y を進めながら置く）

static NSTextField *AFMakeLabel(NSView *parent, NSRect frame, NSString *text, NSFont *font,
                                NSTextAlignment alignment, NSColor *color)
{
    NSTextField *label = [[NSTextField alloc] initWithFrame:frame];
    [label setStringValue:text ? text : @""];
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

static void AFAddSeparator(NSView *parent, CGFloat y)
{
    NSBox *line = [[[NSBox alloc] initWithFrame:NSMakeRect(14, y, kPanelWidth - 28, 1)] autorelease];
    [line setBoxType:NSBoxSeparator];
    [parent addSubview:line];
}

- (NSPopUpButton *)makePermissionPopupAt:(NSRect)frame in:(NSView *)parent tag:(int)tag
{
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:frame pullsDown:NO];
    [[popup cell] setControlSize:NSSmallControlSize];
    [popup setFont:[NSFont systemFontOfSize:11]];
    [popup addItemWithTitle:AFLocalized(@"Read & Write")];
    [popup addItemWithTitle:AFLocalized(@"Read only")];
    [popup addItemWithTitle:AFLocalized(@"No Access")];
    [popup setTag:tag];
    [popup setTarget:self];
    [popup setAction:@selector(permissionChanged:)];
    [popup setEnabled:NO];   // 読み込みが終わるまで
    [parent addSubview:popup];
    return popup;
}

- (void)buildUI
{
    NSFont *small = [NSFont systemFontOfSize:11];
    NSFont *smallBold = [NSFont boldSystemFontOfSize:11];
    NSColor *black = [NSColor blackColor];
    NSColor *grey = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
    NSString *loading = AFLocalized(@"Calculating...");

    AFFlippedView *content = [[[AFFlippedView alloc] initWithFrame:NSMakeRect(0, 0, kPanelWidth, 400)] autorelease];
    CGFloat y = 12;

    // 見出し: アイコン、名前、サイズ、変更日（Snow Leopard と同じ並び）
    iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(14, y, 32, 32)];
    [iconView setImageScaling:NSScaleProportionally];
    [content addSubview:iconView];
    nameLabel = AFMakeLabel(content, NSMakeRect(54, y - 1, kPanelWidth - 68, 17), [path lastPathComponent],
                            [NSFont boldSystemFontOfSize:13], NSLeftTextAlignment, black);
    headerSizeLabel = AFMakeLabel(content, NSMakeRect(54, y + 16, 110, 14), loading, small, NSLeftTextAlignment, grey);
    headerDateLabel = AFMakeLabel(content, NSMakeRect(54, y + 30, kPanelWidth - 68, 14), @"", small,
                                  NSLeftTextAlignment, grey);
    y += 54;
    AFAddSeparator(content, y);
    y += 8;

    // 一般情報
    [AFMakeLabel(content, NSMakeRect(14, y, 200, 15), AFLocalized(@"General:"), smallBold,
                 NSLeftTextAlignment, black) release];
    y += 20;
    NSArray *rowTitles = [NSArray arrayWithObjects:AFLocalized(@"Kind:"), AFLocalized(@"Size:"),
                          AFLocalized(@"Where:"), AFLocalized(@"Created:"), AFLocalized(@"Modified:"), nil];
    NSTextField **rowValues[5] = { &kindValue, &sizeValue, &whereValue, &createdValue, &modifiedValue };
    int i;
    for (i = 0; i < 5; i++) {
        [AFMakeLabel(content, NSMakeRect(14, y, 72, 15), [rowTitles objectAtIndex:i], small,
                     NSRightTextAlignment, grey) release];
        *rowValues[i] = AFMakeLabel(content, NSMakeRect(92, y, kPanelWidth - 106, 15), loading, small,
                                    NSLeftTextAlignment, black);
        y += 18;
    }
    [whereValue setStringValue:[[path stringByDeletingLastPathComponent] stringByAbbreviatingWithTildeInPath]];
    [[whereValue cell] setLineBreakMode:NSLineBreakByTruncatingHead];
    y += 6;
    AFAddSeparator(content, y);
    y += 8;

    // 名前と拡張子
    [AFMakeLabel(content, NSMakeRect(14, y, 200, 15), AFLocalized(@"Name & Extension:"), smallBold,
                 NSLeftTextAlignment, black) release];
    y += 20;
    nameField = [[NSTextField alloc] initWithFrame:NSMakeRect(16, y, kPanelWidth - 32, 20)];
    [nameField setFont:small];
    [nameField setStringValue:[path lastPathComponent]];
    [nameField setTarget:self];
    [nameField setAction:@selector(nameEdited:)];
    [content addSubview:nameField];
    y += 30;
    AFAddSeparator(content, y);
    y += 8;

    // 共有とアクセス権
    [AFMakeLabel(content, NSMakeRect(14, y, 200, 15), AFLocalized(@"Sharing & Permissions:"), smallBold,
                 NSLeftTextAlignment, black) release];
    y += 22;
    ownerLabel = AFMakeLabel(content, NSMakeRect(14, y + 3, 120, 15), @"", small, NSLeftTextAlignment, black);
    ownerPopup = [self makePermissionPopupAt:NSMakeRect(140, y, kPanelWidth - 154, 22) in:content tag:0];
    y += 26;
    groupLabel = AFMakeLabel(content, NSMakeRect(14, y + 3, 120, 15), @"", small, NSLeftTextAlignment, black);
    groupPopup = [self makePermissionPopupAt:NSMakeRect(140, y, kPanelWidth - 154, 22) in:content tag:1];
    y += 26;
    [AFMakeLabel(content, NSMakeRect(14, y + 3, 120, 15), AFLocalized(@"everyone"), small,
                 NSLeftTextAlignment, black) release];
    everyonePopup = [self makePermissionPopupAt:NSMakeRect(140, y, kPanelWidth - 154, 22) in:content tag:2];
    y += 36;

    // 中身の高さに合わせてパネルの大きさを決める
    [content setFrameSize:NSMakeSize(kPanelWidth, y)];
    [[self window] setContentView:content];
    [[self window] setContentSize:NSMakeSize(kPanelWidth, y)];
}

// ---------------------------------------------------------------------------
// 情報の読み込み（裏のスレッド）

- (void)startLoading
{
    [NSThread detachNewThreadSelector:@selector(loadInBackground:) toTarget:self withObject:path];
}

- (void)loadInBackground:(NSString *)aPath
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    const char *cpath = [aPath fileSystemRepresentation];

    struct stat st;
    if (lstat(cpath, &st) == 0) {
        BOOL dir = S_ISDIR(st.st_mode);
        if (S_ISLNK(st.st_mode)) {
            struct stat target;
            if (stat(cpath, &target) == 0) dir = S_ISDIR(target.st_mode);
        }
        [info setObject:[NSNumber numberWithBool:dir] forKey:@"isDirectory"];
        [info setObject:[NSNumber numberWithUnsignedLongLong:(unsigned long long)st.st_size] forKey:@"size"];
        [info setObject:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime] forKey:@"modified"];
        [info setObject:[NSNumber numberWithUnsignedInt:(unsigned int)(st.st_mode & 0777)] forKey:@"mode"];
        [info setObject:[NSNumber numberWithInt:(int)st.st_uid] forKey:@"uid"];

        // 持ち主とグループの名前（スレッドから呼んでよい _r 版を使う）
        char buffer[4096];
        struct passwd pw, *pwResult = NULL;
        if (getpwuid_r(st.st_uid, &pw, buffer, sizeof(buffer), &pwResult) == 0 && pwResult != NULL) {
            [info setObject:[NSString stringWithUTF8String:pw.pw_name] forKey:@"owner"];
        } else {
            [info setObject:[NSString stringWithFormat:@"%d", (int)st.st_uid] forKey:@"owner"];
        }
        struct group gr, *grResult = NULL;
        if (getgrgid_r(st.st_gid, &gr, buffer, sizeof(buffer), &grResult) == 0 && grResult != NULL) {
            [info setObject:[NSString stringWithUTF8String:gr.gr_name] forKey:@"group"];
        } else {
            [info setObject:[NSString stringWithFormat:@"%d", (int)st.st_gid] forKey:@"group"];
        }
    }

    // 作成日（stat では古い OS で取れないので File Manager から）
    FSRef ref;
    if (FSPathMakeRef((const UInt8 *)cpath, &ref, NULL) == noErr) {
        FSCatalogInfo catalog;
        if (FSGetCatalogInfo(&ref, kFSCatInfoCreateDate, &catalog, NULL, NULL, NULL) == noErr) {
            CFAbsoluteTime absolute;
            if (UCConvertUTCDateTimeToCFAbsoluteTime(&catalog.createDate, &absolute) == noErr && absolute > 0) {
                [info setObject:[NSDate dateWithTimeIntervalSinceReferenceDate:absolute] forKey:@"created"];
            }
        }
    }

    struct statfs fs;
    BOOL network = (statfs(cpath, &fs) == 0) && (fs.f_flags & MNT_LOCAL) == 0;
    [info setObject:[NSNumber numberWithBool:network] forKey:@"network"];

    [self performSelectorOnMainThread:@selector(basicInfoLoaded:) withObject:info waitUntilDone:NO];

    // フォルダなら中身の合計サイズを数える（パネルが閉じられたら途中でやめる）
    if ([[info objectForKey:@"isDirectory"] boolValue]) {
        unsigned long long total = 0;
        unsigned long count = 0;
        char *paths[2] = { (char *)cpath, NULL };
        FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
        if (fts != NULL) {
            FTSENT *node;
            while ((node = fts_read(fts)) != NULL && !closed) {
                if (node->fts_info == FTS_F || node->fts_info == FTS_SL) {
                    total += (unsigned long long)node->fts_statp->st_size;
                    count++;
                } else if (node->fts_info == FTS_D && node->fts_level > 0) {
                    count++;
                }
            }
            fts_close(fts);
        }
        if (!closed) {
            NSDictionary *folderInfo = [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithUnsignedLongLong:total], @"total",
                [NSNumber numberWithUnsignedLong:count], @"count", nil];
            [self performSelectorOnMainThread:@selector(folderSizeLoaded:) withObject:folderInfo waitUntilDone:NO];
        }
    }
    [pool release];
}

- (void)basicInfoLoaded:(NSDictionary *)info
{
    if (closed || [info count] == 0) return;
    isFolder = [[info objectForKey:@"isDirectory"] boolValue];
    mode = [[info objectForKey:@"mode"] unsignedIntValue];
    ownerUID = [[info objectForKey:@"uid"] intValue];

    // アイコンと種類は、一覧と同じ仕組みで（NAS ではファイルに触らずに）決める
    [entry release];
    entry = [[AFFileEntry alloc] initWithPath:path name:[path lastPathComponent] isDirectory:isFolder
                                         size:[[info objectForKey:@"size"] unsignedLongLongValue]
                             modificationDate:[info objectForKey:@"modified"]
                              onNetworkVolume:[[info objectForKey:@"network"] boolValue]];
    isFolder = [entry isFolder];
    NSImage *icon = [[[entry largeIcon] copy] autorelease];
    AFSetImageSize(icon, NSMakeSize(32, 32));
    [iconView setImage:icon];
    [kindValue setStringValue:[entry kind]];

    if (!isFolder) {
        NSString *sizeText = AFFormatByteCount([entry size]);
        [sizeValue setStringValue:[NSString stringWithFormat:AFLocalized(@"%@ (%llu bytes)"),
                                   sizeText, [entry size]]];
        [headerSizeLabel setStringValue:sizeText];
    }
    NSDate *created = [info objectForKey:@"created"];
    [createdValue setStringValue:created ? AFFormatDate(created) : @"--"];
    [modifiedValue setStringValue:AFFormatDate([entry modificationDate])];
    [headerDateLabel setStringValue:[NSString stringWithFormat:AFLocalized(@"Modified: %@"),
                                     AFFormatDate([entry modificationDate])]];

    [ownerLabel setStringValue:[NSString stringWithFormat:AFLocalized(@"%@ (Me)"), [info objectForKey:@"owner"]]];
    if (ownerUID != (int)getuid()) {
        [ownerLabel setStringValue:[info objectForKey:@"owner"]];
    }
    [groupLabel setStringValue:[info objectForKey:@"group"]];
    [ownerPopup selectItemAtIndex:AFPermissionChoice((mode >> 6) & 07)];
    [groupPopup selectItemAtIndex:AFPermissionChoice((mode >> 3) & 07)];
    [everyonePopup selectItemAtIndex:AFPermissionChoice(mode & 07)];
    // 変えられるのは持ち主だけ
    BOOL canChange = (ownerUID == (int)getuid());
    [ownerPopup setEnabled:canChange];
    [groupPopup setEnabled:canChange];
    [everyonePopup setEnabled:canChange];
}

- (void)folderSizeLoaded:(NSDictionary *)folderInfo
{
    if (closed) return;
    unsigned long long total = [[folderInfo objectForKey:@"total"] unsignedLongLongValue];
    unsigned long count = [[folderInfo objectForKey:@"count"] unsignedLongValue];
    NSString *sizeText = AFFormatByteCount(total);
    [sizeValue setStringValue:[NSString stringWithFormat:AFLocalized(@"%@ for %lu items"), sizeText, count]];
    [headerSizeLabel setStringValue:sizeText];
}

// ---------------------------------------------------------------------------
// 変更

- (void)nameEdited:(id)sender
{
    NSString *newName = [nameField stringValue];
    if ([newName isEqualToString:[path lastPathComponent]]) return;

    NSString *message = nil;
    NSString *newPath = [AFFileOperations renamePath:path toName:newName errorMessage:&message];
    if (newPath == nil) {
        NSBeep();
        NSRunAlertPanel(AFLocalized(@"The name can't be changed."), @"%@",
                        AFLocalized(@"OK"), nil, nil, message ? message : @"");
        [nameField setStringValue:[path lastPathComponent]];
        return;
    }
    // パネルの登録とタイトルも新しい名前に
    [[self retain] autorelease];
    [gOpenPanels removeObjectForKey:path];
    [path release];
    path = [newPath copy];
    [gOpenPanels setObject:self forKey:path];
    [[self window] setTitle:[NSString stringWithFormat:AFLocalized(@"%@ Info"), [path lastPathComponent]]];
    [nameLabel setStringValue:[path lastPathComponent]];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFFolderContentsChangedNotification
                                                        object:[path stringByDeletingLastPathComponent]];
}

- (void)permissionChanged:(NSPopUpButton *)sender
{
    int shift = ([sender tag] == 0) ? 6 : ([sender tag] == 1 ? 3 : 0);
    unsigned int bits = AFPermissionBits((int)[sender indexOfSelectedItem], isFolder);
    unsigned int newMode = (mode & ~(07u << shift)) | (bits << shift);
    if (chmod([path fileSystemRepresentation], (mode_t)newMode) == 0) {
        mode = newMode;
    } else {
        NSBeep();
        [sender selectItemAtIndex:AFPermissionChoice((mode >> shift) & 07)];
    }
}

@end
