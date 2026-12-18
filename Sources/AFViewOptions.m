// AFViewOptions.m

#import "AFViewOptions.h"

NSString *const AFViewOptionsChangedNotification = @"AFViewOptionsChanged";
NSString *const AFViewModeDidChangeNotification = @"AFViewModeDidChange";

NSString *const AFIconSizeKey = @"AFIconSize";
NSString *const AFIconTextSizeKey = @"AFIconTextSize";
NSString *const AFListTextSizeKey = @"AFListTextSize";
NSString *const AFListIconSizeKey = @"AFListIconSize";
NSString *const AFColumnTextSizeKey = @"AFColumnTextSize";
NSString *const AFColumnShowIconsKey = @"AFColumnShowIcons";
NSString *const AFSidebarTextSizeKey = @"AFSidebarTextSize";

// 表示モードの番号（AFBrowserWindowController.h と同じ）
enum { kModeIcon = 0, kModeList = 1, kModeColumn = 2 };

static CGFloat AFFloatOption(NSString *key, CGFloat fallback, CGFloat minimum, CGFloat maximum)
{
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    if (![value respondsToSelector:@selector(floatValue)]) return fallback;
    CGFloat number = [value floatValue];
    if (number < minimum || number > maximum) return fallback;
    return number;
}

CGFloat AFIconViewIconSize(void) { return AFFloatOption(AFIconSizeKey, 64, 16, 128); }
CGFloat AFIconViewTextSize(void) { return AFFloatOption(AFIconTextSizeKey, 12, 10, 16); }
CGFloat AFListTextSize(void)     { return AFFloatOption(AFListTextSizeKey, 12, 10, 16); }
CGFloat AFColumnTextSize(void)   { return AFFloatOption(AFColumnTextSizeKey, 12, 10, 16); }

CGFloat AFListIconSize(void)
{
    return AFFloatOption(AFListIconSizeKey, 16, 16, 32) >= 24 ? 32 : 16;
}

CGFloat AFSidebarTextSize(void)
{
    CGFloat size = AFFloatOption(AFSidebarTextSizeKey, 12, 12, 18);
    return (size == 14 || size == 18) ? size : 12;
}

BOOL AFColumnShowsIcons(void)
{
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:AFColumnShowIconsKey];
    return value == nil ? YES : [value boolValue];
}

void AFSetViewOption(NSString *key, id value)
{
    if (key == nil || value == nil) return;
    [[NSUserDefaults standardUserDefaults] setObject:value forKey:key];
    [[NSNotificationCenter defaultCenter] postNotificationName:AFViewOptionsChangedNotification object:key];
}

CGFloat AFLineHeightForFont(NSFont *font)
{
    return ceil([font ascender] - [font descender] + 1);
}

// ---------------------------------------------------------------------------

@interface NSObject (AFViewOptionsWindow)
- (int)viewMode;
@end

@interface AFViewOptionsPanel (Private)
- (void)rebuild;
@end

@implementation AFViewOptionsPanel

+ (AFViewOptionsPanel *)sharedPanel
{
    static AFViewOptionsPanel *shared = nil;
    if (shared == nil) shared = [[AFViewOptionsPanel alloc] init];
    return shared;
}

- (id)init
{
    self = [super init];
    if (self) {
        shownMode = -1;
        // Snow Leopard と同じ、小さいタイトルバーの補助パネル
        panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 240, 160)
                                           styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSUtilityWindowMask)
                                             backing:NSBackingStoreBuffered
                                               defer:YES];
        [panel setFloatingPanel:YES];
        [panel setHidesOnDeactivate:YES];
        [panel setBecomesKeyOnlyIfNeeded:YES];
        [panel setReleasedWhenClosed:NO];
        [panel setFrameAutosaveName:@"AFViewOptionsPanel"];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(contextChanged:) name:NSWindowDidBecomeMainNotification object:nil];
        [nc addObserver:self selector:@selector(contextChanged:) name:AFViewModeDidChangeNotification object:nil];
        [nc addObserver:self selector:@selector(optionsChanged:) name:AFViewOptionsChangedNotification object:nil];
    }
    return self;
}

- (BOOL)isVisible
{
    return [panel isVisible];
}

- (void)toggle
{
    if ([panel isVisible]) {
        [panel orderOut:nil];
        return;
    }
    static BOOL positioned = NO;
    if (!positioned) {
        positioned = YES;
        // 前に置いた場所が保存されていなければ、手前のウインドウの右上あたりに出す
        if ([[NSUserDefaults standardUserDefaults] objectForKey:@"NSWindow Frame AFViewOptionsPanel"] == nil) {
            NSWindow *front = [NSApp mainWindow];
            if (front != nil) {
                NSRect f = [front frame];
                [panel setFrameTopLeftPoint:NSMakePoint(NSMaxX(f) - 60, NSMaxY(f) - 60)];
            } else {
                [panel center];
            }
        }
    }
    shownMode = -1;
    [self rebuild];   // 上端をそろえたまま、表示モードに合った高さにする
    [panel orderFront:nil];
}

- (id)mainBrowserWindowController
{
    id controller = [[NSApp mainWindow] windowController];
    return [controller respondsToSelector:@selector(viewMode)] ? controller : nil;
}

- (void)contextChanged:(NSNotification *)note
{
    if ([panel isVisible]) [self rebuild];
}

- (void)optionsChanged:(NSNotification *)note
{
    // ステータスバーのスライダーで変えたときも、パネルの値を合わせる
    if (iconSizeSlider != nil && [[note object] isEqual:AFIconSizeKey]) {
        [iconSizeSlider setFloatValue:AFIconViewIconSize()];
        [iconSizeLabel setStringValue:[NSString stringWithFormat:AFLocalized(@"Icon size: %d x %d"),
                                       (int)AFIconViewIconSize(), (int)AFIconViewIconSize()]];
    }
}

// ---------------------------------------------------------------------------
// 部品（上から順に積む）

- (NSTextField *)addLabel:(NSString *)text at:(NSPoint)origin width:(CGFloat)width bold:(BOOL)bold
{
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(origin.x, origin.y, width, 16)] autorelease];
    [label setStringValue:text];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:(bold ? [NSFont boldSystemFontOfSize:11] : [NSFont systemFontOfSize:11])];
    [[panel contentView] addSubview:label];
    return label;
}

- (void)addTextSizePopUpForKey:(NSString *)key value:(CGFloat)value top:(CGFloat *)y
{
    *y -= 24;
    [self addLabel:AFLocalized(@"Text size:") at:NSMakePoint(16, *y + 3) width:90 bold:YES];
    NSPopUpButton *popUp = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, *y, 80, 22) pullsDown:NO] autorelease];
    [[popUp cell] setControlSize:NSSmallControlSize];
    [popUp setFont:[NSFont systemFontOfSize:11]];
    int size;
    for (size = 10; size <= 16; size++) {
        [popUp addItemWithTitle:[NSString stringWithFormat:AFLocalized(@"%d pt"), size]];
        [[popUp lastItem] setTag:size];
    }
    [popUp selectItemWithTag:(int)value];
    [popUp setTarget:self];
    [popUp setAction:@selector(textSizeChosen:)];
    // どの表示のテキストサイズかは、ボタン自体の tag で見分ける
    // （NSPopUpButtonCell の representedObject は選んだ項目のものに置き換わるので使えない）
    [popUp setTag:([key isEqualToString:AFIconTextSizeKey] ? kModeIcon
                   : [key isEqualToString:AFListTextSizeKey] ? kModeList : kModeColumn)];
    [[panel contentView] addSubview:popUp];
}

- (void)textSizeChosen:(id)sender
{
    int mode = (int)[sender tag];
    NSString *key = (mode == kModeIcon) ? AFIconTextSizeKey
                  : (mode == kModeList) ? AFListTextSizeKey : AFColumnTextSizeKey;
    AFSetViewOption(key, [NSNumber numberWithInt:(int)[[sender selectedItem] tag]]);
}

- (void)iconSizeSlid:(id)sender
{
    CGFloat size = floor([sender floatValue] / 8.0 + 0.5) * 8.0;
    if (size < 16) size = 16;
    AFSetViewOption(AFIconSizeKey, [NSNumber numberWithFloat:size]);
}

- (void)listIconSizeChosen:(id)sender
{
    int size = [[sender selectedCell] tag];
    AFSetViewOption(AFListIconSizeKey, [NSNumber numberWithInt:size]);
}

- (void)columnShowIconsToggled:(id)sender
{
    AFSetViewOption(AFColumnShowIconsKey, [NSNumber numberWithBool:([sender state] == NSOnState)]);
}

- (void)sidebarSizeChosen:(id)sender
{
    AFSetViewOption(AFSidebarTextSizeKey, [NSNumber numberWithInt:(int)[[sender selectedItem] tag]]);
}

// どの表示でも一番下に出す、サイドバーの文字の大きさ（区切り線の下）
- (void)addSidebarSection
{
    NSBox *line = [[[NSBox alloc] initWithFrame:NSMakeRect(12, 40, 216, 1)] autorelease];
    [line setBoxType:NSBoxSeparator];
    [[panel contentView] addSubview:line];
    [self addLabel:AFLocalized(@"Sidebar:") at:NSMakePoint(16, 15) width:90 bold:YES];
    NSPopUpButton *popUp = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(104, 12, 80, 22) pullsDown:NO] autorelease];
    [[popUp cell] setControlSize:NSSmallControlSize];
    [popUp setFont:[NSFont systemFontOfSize:11]];
    NSArray *titles = [NSArray arrayWithObjects:AFLocalized(@"Small"), AFLocalized(@"Medium"), AFLocalized(@"Large"), nil];
    int sizes[3] = { 12, 14, 18 };
    int i;
    for (i = 0; i < 3; i++) {
        [popUp addItemWithTitle:[titles objectAtIndex:i]];
        [[popUp lastItem] setTag:sizes[i]];
    }
    [popUp selectItemWithTag:(int)AFSidebarTextSize()];
    [popUp setTarget:self];
    [popUp setAction:@selector(sidebarSizeChosen:)];
    [[panel contentView] addSubview:popUp];
}

- (void)rebuild
{
    id controller = [self mainBrowserWindowController];
    int mode = controller != nil ? [controller viewMode] : kModeList;
    if (controller != nil) {
        [panel setTitle:[[controller window] title]];
    }
    if (mode == shownMode) return;
    shownMode = mode;

    // 中身を作り直す
    NSView *content = [panel contentView];
    NSArray *old = [[[content subviews] copy] autorelease];
    [old makeObjectsPerformSelector:@selector(removeFromSuperview)];
    iconSizeSlider = nil;
    iconSizeLabel = nil;
    [self addSidebarSection];

    CGFloat height = ((mode == kModeIcon) ? 120 : (mode == kModeList ? 130 : 96)) + 48;   // サイドバーの分
    NSRect frame = [panel frame];
    NSRect contentRect = [panel contentRectForFrameRect:frame];
    CGFloat top = NSMaxY(frame);
    contentRect.size.height = height;
    frame = [panel frameRectForContentRect:contentRect];
    frame.origin.y = top - frame.size.height;   // 上端をそろえたまま高さを変える
    [panel setFrame:frame display:NO];

    CGFloat y = height - 8;
    if (mode == kModeIcon) {
        y -= 20;
        iconSizeLabel = [self addLabel:@"" at:NSMakePoint(16, y) width:200 bold:YES];
        [iconSizeLabel setStringValue:[NSString stringWithFormat:AFLocalized(@"Icon size: %d x %d"),
                                       (int)AFIconViewIconSize(), (int)AFIconViewIconSize()]];
        y -= 24;
        iconSizeSlider = [[[NSSlider alloc] initWithFrame:NSMakeRect(16, y, 208, 20)] autorelease];
        [[iconSizeSlider cell] setControlSize:NSSmallControlSize];
        [iconSizeSlider setMinValue:16];
        [iconSizeSlider setMaxValue:128];
        [iconSizeSlider setContinuous:YES];
        [iconSizeSlider setFloatValue:AFIconViewIconSize()];
        [iconSizeSlider setTarget:self];
        [iconSizeSlider setAction:@selector(iconSizeSlid:)];
        [content addSubview:iconSizeSlider];
        y -= 12;
        [self addTextSizePopUpForKey:AFIconTextSizeKey value:AFIconViewTextSize() top:&y];
    } else if (mode == kModeList) {
        y -= 8;
        [self addTextSizePopUpForKey:AFListTextSizeKey value:AFListTextSize() top:&y];
        y -= 26;
        [self addLabel:AFLocalized(@"Icon size:") at:NSMakePoint(16, y) width:200 bold:YES];
        y -= 44;
        NSButtonCell *prototype = [[[NSButtonCell alloc] init] autorelease];
        [prototype setButtonType:NSRadioButton];
        [prototype setControlSize:NSSmallControlSize];
        [prototype setFont:[NSFont systemFontOfSize:11]];
        NSMatrix *radios = [[[NSMatrix alloc] initWithFrame:NSMakeRect(24, y, 180, 40)
                                                       mode:NSRadioModeMatrix
                                                  prototype:prototype
                                               numberOfRows:2
                                            numberOfColumns:1] autorelease];
        [radios setCellSize:NSMakeSize(180, 18)];
        [radios setIntercellSpacing:NSMakeSize(0, 4)];
        [[radios cellAtRow:0 column:0] setTitle:AFLocalized(@"Small icons")];
        [[radios cellAtRow:0 column:0] setTag:16];
        [[radios cellAtRow:1 column:0] setTitle:AFLocalized(@"Large icons")];
        [[radios cellAtRow:1 column:0] setTag:32];
        [radios selectCellWithTag:(int)AFListIconSize()];
        [radios setTarget:self];
        [radios setAction:@selector(listIconSizeChosen:)];
        [content addSubview:radios];
    } else {
        y -= 8;
        [self addTextSizePopUpForKey:AFColumnTextSizeKey value:AFColumnTextSize() top:&y];
        y -= 30;
        NSButton *check = [[[NSButton alloc] initWithFrame:NSMakeRect(16, y, 200, 18)] autorelease];
        [check setButtonType:NSSwitchButton];
        [[check cell] setControlSize:NSSmallControlSize];
        [check setFont:[NSFont systemFontOfSize:11]];
        [check setTitle:AFLocalized(@"Show icons")];
        [check setState:(AFColumnShowsIcons() ? NSOnState : NSOffState)];
        [check setTarget:self];
        [check setAction:@selector(columnShowIconsToggled:)];
        [content addSubview:check];
    }
}

@end
