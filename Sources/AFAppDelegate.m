// AFAppDelegate.m

#import "AFAppDelegate.h"
#import "AFFileEntry.h"
#import "AFBrowserWindowController.h"

@interface AFAppDelegate (Menus)
- (void)buildMainMenu;
@end

@implementation AFAppDelegate

- (id)init
{
    self = [super init];
    if (self) {
        windowControllers = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [windowControllers release];
    [super dealloc];
}

- (void)applicationWillFinishLaunching:(NSNotification *)note
{
    [self buildMainMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    // 現行の macOS でダークモードにしていても、当時と同じ明るい Aqua で表示する
    // （10.13 以前には無い仕組みなので、あるときだけ使う）
    Class appearanceClass = NSClassFromString(@"NSAppearance");
    if (appearanceClass != nil && [NSApp respondsToSelector:@selector(setAppearance:)]) {
        id aqua = [appearanceClass performSelector:@selector(appearanceNamed:) withObject:@"NSAppearanceNameAqua"];
        [NSApp performSelector:@selector(setAppearance:) withObject:aqua];
    }

    [self openBrowserWindowAtPath:NSHomeDirectory()];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    return YES;
}

- (void)openBrowserWindowAtPath:(NSString *)path
{
    AFBrowserWindowController *controller = [[AFBrowserWindowController alloc] initWithPath:path];
    NSWindow *window = [controller window];

    // 2枚目以降は、前のウインドウから少しずらして重ならないようにする
    if ([windowControllers count] > 0) {
        NSWindow *front = [[windowControllers lastObject] window];
        NSRect frame = [front frame];
        [window setFrameTopLeftPoint:NSMakePoint(frame.origin.x + 22, frame.origin.y + frame.size.height - 22)];
    }

    [windowControllers addObject:controller];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowWillClose:)
                                                 name:NSWindowWillCloseNotification object:window];
    [controller showWindow:nil];
    [controller release];
}

- (void)windowWillClose:(NSNotification *)note
{
    NSWindow *window = [note object];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowWillCloseNotification object:window];

    NSUInteger count = [windowControllers count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        AFBrowserWindowController *controller = [windowControllers objectAtIndex:i];
        if ([controller window] == window) {
            // 閉じる処理の途中で解放しないよう、少し後で外す
            [windowControllers performSelector:@selector(removeObject:) withObject:controller afterDelay:0];
            break;
        }
    }
}

- (IBAction)newWindow:(id)sender
{
    [self openBrowserWindowAtPath:NSHomeDirectory()];
}

// ---------------------------------------------------------------------------
// メニューバー（nib を使わずコードで作る）

static NSMenuItem *AFAddItem(NSMenu *menu, NSString *title, SEL action, NSString *key, NSUInteger modifiers)
{
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    [item setKeyEquivalentModifierMask:modifiers];
    return item;
}

static NSMenu *AFAddSubmenu(NSMenu *mainMenu, NSString *title)
{
    NSMenuItem *holder = [mainMenu addItemWithTitle:title action:NULL keyEquivalent:@""];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:title] autorelease];
    [holder setSubmenu:menu];
    return menu;
}

- (void)buildMainMenu
{
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"MainMenu"] autorelease];
    NSUInteger cmd = NSCommandKeyMask;
    NSUInteger cmdShift = NSCommandKeyMask | NSShiftKeyMask;
    NSString *appName = @"AquaFinder";

    // アプリケーションメニュー
    NSMenu *appMenu = AFAddSubmenu(mainMenu, appName);
    AFAddItem(appMenu, [NSString stringWithFormat:AFLocalized(@"About %@"), appName],
              @selector(orderFrontStandardAboutPanel:), @"", 0);
    [appMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(appMenu, [NSString stringWithFormat:AFLocalized(@"Hide %@"), appName], @selector(hide:), @"h", cmd);
    AFAddItem(appMenu, AFLocalized(@"Hide Others"), @selector(hideOtherApplications:), @"h",
              NSCommandKeyMask | NSAlternateKeyMask);
    AFAddItem(appMenu, AFLocalized(@"Show All"), @selector(unhideAllApplications:), @"", 0);
    [appMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(appMenu, [NSString stringWithFormat:AFLocalized(@"Quit %@"), appName], @selector(terminate:), @"q", cmd);
    // setAppleMenu: は 10.4 以降のヘッダから消えているが、nib なしでアプリメニューを
    // 正しく扱わせるには必要（古いOSでは特に）。あるときだけ呼ぶ。
    if ([NSApp respondsToSelector:@selector(setAppleMenu:)]) {
        [NSApp performSelector:@selector(setAppleMenu:) withObject:appMenu];
    }

    // ファイル
    NSMenu *fileMenu = AFAddSubmenu(mainMenu, AFLocalized(@"File"));
    [AFAddItem(fileMenu, AFLocalized(@"New Window"), @selector(newWindow:), @"n", cmd) setTarget:self];
    AFAddItem(fileMenu, AFLocalized(@"New Folder"), @selector(newFolder:), @"n", cmdShift);
    AFAddItem(fileMenu, AFLocalized(@"Open"), @selector(openSelection:), @"o", cmd);
    AFAddItem(fileMenu, AFLocalized(@"Close Window"), @selector(performClose:), @"w", cmd);
    [fileMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(fileMenu, AFLocalized(@"Get Info"), @selector(getInfo:), @"i", cmd);
    AFAddItem(fileMenu, AFLocalized(@"Quick Look"), @selector(toggleQuickLook:), @"y", cmd);
    [fileMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(fileMenu, AFLocalized(@"Duplicate"), @selector(duplicateSelection:), @"d", cmd);
    AFAddItem(fileMenu, AFLocalized(@"Rename..."), @selector(renameSelection:), @"", 0);
    AFAddItem(fileMenu, AFLocalized(@"Add to Sidebar"), @selector(addToSidebar:), @"t", cmd);
    [fileMenu addItem:[NSMenuItem separatorItem]];
    // ラベル（Finder の色の並び: なし・レッド・オレンジ・イエロー・グリーン・ブルー・パープル・グレイ）
    NSMenuItem *labelItem = [fileMenu addItemWithTitle:AFLocalized(@"Label:") action:NULL keyEquivalent:@""];
    NSMenu *labelMenu = [[[NSMenu alloc] initWithTitle:AFLocalized(@"Label:")] autorelease];
    int order[8] = { 0, 6, 7, 5, 2, 4, 3, 1 };
    int i;
    for (i = 0; i < 8; i++) {
        NSMenuItem *item = AFAddItem(labelMenu, AFLabelName(order[i]), @selector(applyLabel:), @"", 0);
        [item setTag:order[i]];
        // 色の丸（「なし」は灰色の枠だけ）
        NSImage *swatch = [[[NSImage alloc] initWithSize:NSMakeSize(12, 12)] autorelease];
        [swatch lockFocus];
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(1, 1, 10, 10)];
        NSColor *color = AFLabelColor(order[i]);
        if (color != nil) {
            [color set];
            [circle fill];
        }
        [[NSColor colorWithCalibratedWhite:0.45 alpha:1.0] set];
        [circle setLineWidth:1.0];
        [circle stroke];
        [swatch unlockFocus];
        [item setImage:swatch];
    }
    [labelItem setSubmenu:labelMenu];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    unichar backspace = NSBackspaceCharacter;
    AFAddItem(fileMenu, AFLocalized(@"Move to Trash"), @selector(moveSelectionToTrash:),
              [NSString stringWithCharacters:&backspace length:1], cmd);
    AFAddItem(fileMenu, AFLocalized(@"Eject"), @selector(eject:), @"e", cmd);

    // 編集（名前の入力などテキスト編集用）
    NSMenu *editMenu = AFAddSubmenu(mainMenu, AFLocalized(@"Edit"));
    AFAddItem(editMenu, AFLocalized(@"Undo"), @selector(undo:), @"z", cmd);
    AFAddItem(editMenu, AFLocalized(@"Redo"), @selector(redo:), @"z", cmdShift);
    [editMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(editMenu, AFLocalized(@"Cut"), @selector(cut:), @"x", cmd);
    AFAddItem(editMenu, AFLocalized(@"Copy"), @selector(copy:), @"c", cmd);
    AFAddItem(editMenu, AFLocalized(@"Paste"), @selector(paste:), @"v", cmd);
    AFAddItem(editMenu, AFLocalized(@"Select All"), @selector(selectAll:), @"a", cmd);

    // 表示（⌘1〜⌘3。tag が表示モード: 0=アイコン, 1=リスト, 2=カラム）
    NSMenu *viewMenu = AFAddSubmenu(mainMenu, AFLocalized(@"View"));
    [AFAddItem(viewMenu, AFLocalized(@"as Icons"), @selector(selectViewMode:), @"1", cmd) setTag:0];
    [AFAddItem(viewMenu, AFLocalized(@"as List"), @selector(selectViewMode:), @"2", cmd) setTag:1];
    [AFAddItem(viewMenu, AFLocalized(@"as Columns"), @selector(selectViewMode:), @"3", cmd) setTag:2];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    // 整頓順序（アイコン表示の並び。リスト表示の列の見出しでの並べ替えと同じもの）
    NSMenuItem *arrangeItem = [viewMenu addItemWithTitle:AFLocalized(@"Arrange By") action:NULL keyEquivalent:@""];
    NSMenu *arrangeMenu = [[[NSMenu alloc] initWithTitle:AFLocalized(@"Arrange By")] autorelease];
    NSUInteger ctrlCmd = NSControlKeyMask | NSCommandKeyMask;
    [AFAddItem(arrangeMenu, AFLocalized(@"Name"), @selector(arrangeBy:), @"1", ctrlCmd) setRepresentedObject:@"name"];
    [AFAddItem(arrangeMenu, AFLocalized(@"Date Modified"), @selector(arrangeBy:), @"2", ctrlCmd) setRepresentedObject:@"date"];
    [AFAddItem(arrangeMenu, AFLocalized(@"Date Created"), @selector(arrangeBy:), @"3", ctrlCmd) setRepresentedObject:@"created"];
    [AFAddItem(arrangeMenu, AFLocalized(@"Size"), @selector(arrangeBy:), @"4", ctrlCmd) setRepresentedObject:@"size"];
    [AFAddItem(arrangeMenu, AFLocalized(@"Kind"), @selector(arrangeBy:), @"5", ctrlCmd) setRepresentedObject:@"kind"];
    [AFAddItem(arrangeMenu, AFLocalized(@"Label"), @selector(arrangeBy:), @"6", ctrlCmd) setRepresentedObject:@"label"];
    [arrangeItem setSubmenu:arrangeMenu];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(viewMenu, AFLocalized(@"Show View Options"), @selector(toggleViewOptions:), @"j", cmd);

    // 移動（Snow Leopard と同じキー）
    NSMenu *goMenu = AFAddSubmenu(mainMenu, AFLocalized(@"Go"));
    AFAddItem(goMenu, AFLocalized(@"Back"), @selector(goBack:), @"[", cmd);
    AFAddItem(goMenu, AFLocalized(@"Forward"), @selector(goForward:), @"]", cmd);
    unichar up = NSUpArrowFunctionKey;
    AFAddItem(goMenu, AFLocalized(@"Enclosing Folder"), @selector(goToEnclosingFolder:),
              [NSString stringWithCharacters:&up length:1], cmd);
    [goMenu addItem:[NSMenuItem separatorItem]];

    NSString *desktop = nil, *documents = nil;
    NSArray *found = NSSearchPathForDirectoriesInDomains(NSDesktopDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) desktop = [found objectAtIndex:0];
    found = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if ([found count] > 0) documents = [found objectAtIndex:0];

    NSArray *places = [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:AFLocalized(@"Home"), NSHomeDirectory(), @"h", nil],
        [NSArray arrayWithObjects:AFLocalized(@"Desktop"), (desktop ? desktop : @""), @"d", nil],
        [NSArray arrayWithObjects:AFLocalized(@"Documents"), (documents ? documents : @""), @"o", nil],
        [NSArray arrayWithObjects:AFLocalized(@"Applications"), @"/Applications", @"a", nil],
        [NSArray arrayWithObjects:AFLocalized(@"Utilities"), @"/Applications/Utilities", @"u", nil],
        nil];
    NSEnumerator *e = [places objectEnumerator];
    NSArray *place;
    while ((place = [e nextObject]) != nil) {
        if ([[place objectAtIndex:1] length] == 0) continue;
        NSMenuItem *item = AFAddItem(goMenu, [place objectAtIndex:0], @selector(goToPlace:),
                                     [place objectAtIndex:2], cmdShift);
        [item setRepresentedObject:[place objectAtIndex:1]];
    }

    // ウインドウ
    NSMenu *windowMenu = AFAddSubmenu(mainMenu, AFLocalized(@"Window"));
    AFAddItem(windowMenu, AFLocalized(@"Minimize"), @selector(performMiniaturize:), @"m", cmd);
    AFAddItem(windowMenu, AFLocalized(@"Zoom"), @selector(performZoom:), @"", 0);
    [windowMenu addItem:[NSMenuItem separatorItem]];
    AFAddItem(windowMenu, AFLocalized(@"Bring All to Front"), @selector(arrangeInFront:), @"", 0);

    [NSApp setMainMenu:mainMenu];
    [NSApp setWindowsMenu:windowMenu];
}

@end
