// AFProgressWindow.m

#import "AFProgressWindow.h"

static const CGFloat kRowHeight = 64.0;
static const CGFloat kWindowWidth = 440.0;
static const NSTimeInterval kShowDelay = 0.5;

// 上から下へ行を並べるための、上下反転した入れ物
@interface AFProgressContainer : NSView
@end

@implementation AFProgressContainer
- (BOOL)isFlipped { return YES; }
@end

// ---------------------------------------------------------------------------

@implementation AFProgressRow

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(12, 16, 32, 32)];
        [iconView setImageFrameStyle:NSImageFrameNone];
        [self addSubview:iconView];

        CGFloat textX = 54, textWidth = frame.size.width - textX - 40;
        titleField = [[NSTextField alloc] initWithFrame:NSMakeRect(textX, 42, textWidth, 16)];
        [titleField setEditable:NO];
        [titleField setSelectable:NO];
        [titleField setBordered:NO];
        [titleField setDrawsBackground:NO];
        [titleField setFont:[NSFont systemFontOfSize:12.0]];
        [[titleField cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
        [titleField setAutoresizingMask:NSViewWidthSizable];
        [self addSubview:titleField];

        bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(textX, 24, textWidth, 14)];
        [bar setStyle:NSProgressIndicatorBarStyle];
        [bar setControlSize:NSSmallControlSize];
        [bar setMinValue:0.0];
        [bar setMaxValue:1.0];
        [bar setIndeterminate:YES];
        [bar setAutoresizingMask:NSViewWidthSizable];
        [self addSubview:bar];
        [bar startAnimation:nil];

        detailField = [[NSTextField alloc] initWithFrame:NSMakeRect(textX, 6, textWidth, 14)];
        [detailField setEditable:NO];
        [detailField setSelectable:NO];
        [detailField setBordered:NO];
        [detailField setDrawsBackground:NO];
        [detailField setFont:[NSFont systemFontOfSize:10.0]];
        [detailField setTextColor:[NSColor colorWithCalibratedWhite:0.35 alpha:1.0]];
        [detailField setAutoresizingMask:NSViewWidthSizable];
        [self addSubview:detailField];

        // 停止ボタン（丸い ×）。10.5 以降の停止アイコンがあれば使う
        stopButton = [[NSButton alloc] initWithFrame:NSMakeRect(frame.size.width - 32, 25, 18, 18)];
        [stopButton setBordered:NO];
        [stopButton setButtonType:NSMomentaryChangeButton];
        NSImage *stopImage = [NSImage imageNamed:@"NSStopProgressFreestandingTemplate"];
        if (stopImage != nil) {
            [stopButton setImage:stopImage];
            [[stopButton cell] setImageScaling:NSScaleProportionally];
        } else {
            unichar times = 0x2715;   // ✕
            [stopButton setTitle:[NSString stringWithCharacters:&times length:1]];
            [stopButton setFont:[NSFont boldSystemFontOfSize:12.0]];
        }
        [stopButton setToolTip:AFLocalized(@"Stop")];
        [stopButton setTarget:self];
        [stopButton setAction:@selector(stopClicked:)];
        [stopButton setAutoresizingMask:NSViewMinXMargin];
        [self addSubview:stopButton];
    }
    return self;
}

- (void)dealloc
{
    [iconView release];
    [titleField release];
    [bar release];
    [detailField release];
    [stopButton release];
    [super dealloc];
}

- (void)setTarget:(id)aTarget action:(SEL)anAction
{
    target = aTarget;
    stopAction = anAction;
}

- (void)stopClicked:(id)sender
{
    [stopButton setEnabled:NO];
    [detailField setStringValue:AFLocalized(@"Stopping...")];
    [target performSelector:stopAction withObject:self];
}

- (void)setIcon:(NSImage *)icon
{
    NSImage *copy = [[icon copy] autorelease];
    [copy setSize:NSMakeSize(32, 32)];
    [iconView setImage:copy];
}

- (void)setTitle:(NSString *)title
{
    [titleField setStringValue:(title != nil ? title : @"")];
}

- (void)setDetail:(NSString *)detail
{
    if (![stopButton isEnabled]) return;   // 停止中の表示を上書きしない
    [detailField setStringValue:(detail != nil ? detail : @"")];
}

- (void)setFraction:(double)fraction
{
    if (fraction < 0) {
        if (![bar isIndeterminate]) {
            [bar setIndeterminate:YES];
            [bar startAnimation:nil];
        }
        return;
    }
    if ([bar isIndeterminate]) {
        [bar stopAnimation:nil];
        [bar setIndeterminate:NO];
    }
    [bar setDoubleValue:(fraction > 1.0 ? 1.0 : fraction)];
}

- (void)drawRect:(NSRect)rect
{
    // 行と行のあいだの細い線
    [[NSColor colorWithCalibratedWhite:0.82 alpha:1.0] set];
    NSRectFill(NSMakeRect(0, 0, [self bounds].size.width, 1));
}

@end

// ---------------------------------------------------------------------------

@interface AFProgressWindow (Private)
- (void)layoutRows;
@end

@implementation AFProgressWindow

+ (AFProgressWindow *)sharedWindow
{
    static AFProgressWindow *shared = nil;
    if (shared == nil) shared = [[AFProgressWindow alloc] init];
    return shared;
}

- (id)init
{
    self = [super init];
    if (self) {
        rows = [[NSMutableArray alloc] init];
        pendingRows = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)buildPanel
{
    if (panel != nil) return;
    panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kWindowWidth, kRowHeight)
                                       styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask)
                                         backing:NSBackingStoreBuffered defer:YES];
    [panel setTitle:AFLocalized(@"Copy")];
    [panel setHidesOnDeactivate:NO];
    [panel setFloatingPanel:NO];
    [panel setBecomesKeyOnlyIfNeeded:YES];
    [panel setReleasedWhenClosed:NO];
    rowContainer = [[AFProgressContainer alloc] initWithFrame:[[panel contentView] bounds]];
    [rowContainer setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [[panel contentView] addSubview:rowContainer];
    [panel center];
    // 画面の上のほうに出す（Finder と同じく、作業の邪魔になりにくい位置）
    NSRect frame = [panel frame];
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    frame.origin.y = NSMaxY(screen) - frame.size.height - floor(screen.size.height * 0.2);
    [panel setFrame:frame display:NO];
}

- (AFProgressRow *)addRowWithTarget:(id)target stopAction:(SEL)action
{
    AFProgressRow *row = [[[AFProgressRow alloc] initWithFrame:NSMakeRect(0, 0, kWindowWidth, kRowHeight)] autorelease];
    [row setTarget:target action:action];
    [pendingRows addObject:row];
    [self performSelector:@selector(revealRow:) withObject:row afterDelay:kShowDelay];
    return row;
}

- (void)revealRow:(AFProgressRow *)row
{
    if (![pendingRows containsObject:row]) return;   // もう終わった
    [rows addObject:row];
    [pendingRows removeObject:row];
    [self buildPanel];
    [rowContainer addSubview:row];
    [self layoutRows];
    if (![panel isVisible]) [panel orderFront:nil];
}

- (void)removeRow:(AFProgressRow *)row
{
    if (row == nil) return;
    [[row retain] autorelease];
    [pendingRows removeObject:row];
    if ([rows containsObject:row]) {
        [row removeFromSuperview];
        [rows removeObject:row];
        if ([rows count] == 0) {
            [panel orderOut:nil];
        } else {
            [self layoutRows];
        }
    }
}

- (void)layoutRows
{
    // 行の数に合わせてウインドウの高さを変える（左上の位置は保つ）
    NSUInteger count = [rows count];
    CGFloat height = kRowHeight * (count > 0 ? count : 1);
    NSRect frame = [panel frame];
    NSRect content = [panel contentRectForFrameRect:frame];
    CGFloat top = NSMaxY(frame);
    content.size.height = height;
    frame = [panel frameRectForContentRect:content];
    frame.origin.y = top - frame.size.height;
    [panel setFrame:frame display:YES animate:NO];

    NSUInteger i;
    for (i = 0; i < count; i++) {
        AFProgressRow *row = [rows objectAtIndex:i];
        [row setFrame:NSMakeRect(0, kRowHeight * i, [rowContainer bounds].size.width, kRowHeight)];
    }
    [rowContainer setNeedsDisplay:YES];
}

@end
