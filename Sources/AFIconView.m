// AFIconView.m

#import "AFIconView.h"
#import "AFFileEntry.h"

static const CGFloat kCellWidth = 104.0;
static const CGFloat kCellHeight = 104.0;
static const CGFloat kIconSize = 64.0;
static const CGFloat kTopMargin = 8.0;
static const CGFloat kLabelFontSize = 12.0;

// 角の丸い四角形（NSBezierPath の bezierPathWithRoundedRect は 10.5 からなので自前で作る）
static NSBezierPath *AFRoundedRectPath(NSRect rect, CGFloat radius)
{
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (radius > rect.size.width / 2) radius = rect.size.width / 2;
    if (radius > rect.size.height / 2) radius = rect.size.height / 2;
    CGFloat minX = NSMinX(rect), maxX = NSMaxX(rect), minY = NSMinY(rect), maxY = NSMaxY(rect);
    [path moveToPoint:NSMakePoint(minX + radius, minY)];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(maxX, minY) toPoint:NSMakePoint(maxX, maxY) radius:radius];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(maxX, maxY) toPoint:NSMakePoint(minX, maxY) radius:radius];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(minX, maxY) toPoint:NSMakePoint(minX, minY) radius:radius];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(minX, minY) toPoint:NSMakePoint(maxX, minY) radius:radius];
    [path closePath];
    return path;
}

@interface AFIconView (Private)
- (void)recalculateLayout;
- (NSRect)cellRectAtIndex:(NSUInteger)index;
- (NSUInteger)indexAtPoint:(NSPoint)point;
- (void)scrollIndexToVisible:(NSUInteger)index;
@end

@implementation AFIconView

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        entries = [[NSArray alloc] init];
        selection = [[NSMutableIndexSet alloc] init];
        anchorIndex = NSNotFound;
        columns = 1;
    }
    return self;
}

- (void)dealloc
{
    [entries release];
    [selection release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }        // 上から下へ並べる
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)setEntries:(NSArray *)newEntries
{
    if (newEntries != entries) {
        [entries release];
        entries = [newEntries retain];
    }
    [selection removeAllIndexes];
    anchorIndex = NSNotFound;
    [self recalculateLayout];
    [self scrollPoint:NSZeroPoint];
    [self setNeedsDisplay:YES];
}

- (NSArray *)selectedEntries
{
    NSMutableArray *result = [NSMutableArray array];
    NSUInteger index = [selection firstIndex];
    while (index != NSNotFound) {
        if (index < [entries count]) [result addObject:[entries objectAtIndex:index]];
        index = [selection indexGreaterThanIndex:index];
    }
    return result;
}

- (void)selectEntriesWithPaths:(NSSet *)paths
{
    [selection removeAllIndexes];
    NSUInteger count = [entries count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        if ([paths containsObject:[[entries objectAtIndex:i] path]]) {
            [selection addIndex:i];
        }
    }
    [self setNeedsDisplay:YES];
}

// ---------------------------------------------------------------------------
// 並べ方

- (void)recalculateLayout
{
    NSScrollView *scrollView = [self enclosingScrollView];
    NSSize visible = scrollView ? [scrollView contentSize] : [self frame].size;
    NSUInteger newColumns = (NSUInteger)floor(visible.width / kCellWidth);
    if (newColumns < 1) newColumns = 1;
    columns = newColumns;

    NSUInteger rows = ([entries count] + columns - 1) / columns;
    CGFloat height = kTopMargin + rows * kCellHeight;
    if (height < visible.height) height = visible.height;
    [super setFrameSize:NSMakeSize(visible.width, height)];
}

// ウインドウの幅が変わったら、1行に並ぶ数を数え直す
- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    NSUInteger oldColumns = columns;
    [self recalculateLayout];
    if (columns != oldColumns) {
        [self setNeedsDisplay:YES];
    }
}

- (NSRect)cellRectAtIndex:(NSUInteger)index
{
    // 余った幅は、列の間に均等に配る
    CGFloat totalWidth = [self bounds].size.width;
    CGFloat spare = totalWidth - columns * kCellWidth;
    CGFloat gap = (columns > 0) ? spare / columns : 0;
    NSUInteger row = index / columns;
    NSUInteger column = index % columns;
    return NSMakeRect(floor(gap / 2 + column * (kCellWidth + gap)),
                      kTopMargin + row * kCellHeight,
                      kCellWidth, kCellHeight);
}

- (NSRect)iconRectInCell:(NSRect)cell
{
    return NSMakeRect(NSMidX(cell) - kIconSize / 2, cell.origin.y + 4, kIconSize, kIconSize);
}

- (NSUInteger)indexAtPoint:(NSPoint)point
{
    NSUInteger count = [entries count];
    NSUInteger i;
    // 当たり判定はアイコンと名前の部分だけ（セルの余白をクリックしたら選択解除）
    for (i = 0; i < count; i++) {
        NSRect cell = [self cellRectAtIndex:i];
        if (!NSPointInRect(point, cell)) continue;
        NSRect hit = NSInsetRect(cell, 8, 0);
        hit.size.height -= 4;
        if (NSPointInRect(point, hit)) return i;
        return NSNotFound;
    }
    return NSNotFound;
}

// ---------------------------------------------------------------------------
// 描画

- (void)drawRect:(NSRect)dirtyRect
{
    [[NSColor whiteColor] set];
    NSRectFill(dirtyRect);

    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setAlignment:NSCenterTextAlignment];
    // 単語やハイフンの区切りで改行する（1単語が長すぎるときだけ途中で切れる）
    [paragraph setLineBreakMode:NSLineBreakByWordWrapping];
    NSFont *font = [NSFont systemFontOfSize:kLabelFontSize];
    BOOL focused = ([[self window] firstResponder] == self) && [[self window] isKeyWindow];

    NSUInteger count = [entries count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        NSRect cell = [self cellRectAtIndex:i];
        if (!NSIntersectsRect(cell, dirtyRect)) continue;

        AFFileEntry *entry = [entries objectAtIndex:i];
        BOOL selected = [selection containsIndex:i];
        NSRect iconRect = [self iconRectInCell:cell];

        // 選択中: アイコンの後ろに薄いグレーの角丸
        if (selected) {
            [[NSColor colorWithCalibratedWhite:0.0 alpha:0.12] set];
            [AFRoundedRectPath(NSInsetRect(iconRect, -4, -4), 5) fill];
        }

        NSImage *image = [entry largeIcon];
        if ([image respondsToSelector:@selector(drawInRect:fromRect:operation:fraction:respectFlipped:hints:)]) {
            [image drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositeSourceOver
                     fraction:1.0 respectFlipped:YES hints:nil];
        } else {
            [image setFlipped:YES];
            [image drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
        }

        // 名前（最大2行）
        NSColor *textColor = selected ? [NSColor whiteColor] : [NSColor blackColor];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            font, NSFontAttributeName, textColor, NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
        NSString *name = [entry name];
        CGFloat maxTextWidth = kCellWidth - 8;
        CGFloat lineHeight = ceil([font ascender] - [font descender] + 1);
        CGFloat textWidth = ceil([name sizeWithAttributes:attrs].width) + 2;
        BOOL twoLines = textWidth > maxTextWidth;
        CGFloat labelWidth = twoLines ? maxTextWidth : textWidth;
        NSRect textRect = NSMakeRect(NSMidX(cell) - labelWidth / 2, NSMaxY(iconRect) + 5,
                                     labelWidth, lineHeight * (twoLines ? 2 : 1));

        // 選択中: 名前の後ろに青い角丸（ウインドウが前面でないときはグレー）
        if (selected) {
            NSColor *labelColor = focused
                ? [NSColor colorWithCalibratedRed:0.22 green:0.46 blue:0.84 alpha:1.0]
                : [NSColor colorWithCalibratedWhite:0.55 alpha:1.0];
            [labelColor set];
            [AFRoundedRectPath(NSInsetRect(textRect, -4, -1), 7) fill];
        }

        [NSGraphicsContext saveGraphicsState];
        NSRectClip(textRect);
        [name drawInRect:textRect withAttributes:attrs];
        [NSGraphicsContext restoreGraphicsState];
    }
}

- (BOOL)becomeFirstResponder
{
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    [self setNeedsDisplay:YES];
    return YES;
}

// ---------------------------------------------------------------------------
// マウス

- (void)mouseDown:(NSEvent *)event
{
    [[self window] makeFirstResponder:self];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger index = [self indexAtPoint:point];
    NSUInteger mods = [event modifierFlags];

    if (index == NSNotFound) {
        // 何もないところをクリック: 選択解除（⌘/shift を押していなければ）
        if (!(mods & (NSCommandKeyMask | NSShiftKeyMask))) {
            [selection removeAllIndexes];
            anchorIndex = NSNotFound;
        }
    } else if (mods & NSCommandKeyMask) {
        // ⌘クリック: その1つだけ選択を切り替える
        if ([selection containsIndex:index]) {
            [selection removeIndex:index];
        } else {
            [selection addIndex:index];
        }
        anchorIndex = index;
    } else if ((mods & NSShiftKeyMask) && anchorIndex != NSNotFound) {
        // shift クリック: 起点からそこまでをまとめて選択
        NSUInteger from = anchorIndex < index ? anchorIndex : index;
        NSUInteger to = anchorIndex < index ? index : anchorIndex;
        [selection addIndexesInRange:NSMakeRange(from, to - from + 1)];
    } else {
        if (![selection containsIndex:index]) {
            [selection removeAllIndexes];
            [selection addIndex:index];
        }
        anchorIndex = index;
        if ([event clickCount] == 2) {
            [self setNeedsDisplay:YES];
            [NSApp sendAction:@selector(openSelection:) to:nil from:self];
            return;
        }
    }
    [self setNeedsDisplay:YES];
}

// ---------------------------------------------------------------------------
// キーボード（矢印で移動、⌘↓で開く）

- (void)keyDown:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] != 1) {
        [super keyDown:event];
        return;
    }
    unichar c = [chars characterAtIndex:0];
    NSUInteger mods = [event modifierFlags]
        & (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask | NSShiftKeyMask);
    NSUInteger count = [entries count];

    if (c == NSDownArrowFunctionKey && mods == NSCommandKeyMask) {
        [NSApp sendAction:@selector(openSelection:) to:nil from:self];
        return;
    }
    if ((c == '\r' || c == 3) && mods == 0) {
        // Return で名称変更（Finder と同じ）
        [NSApp sendAction:@selector(renameSelection:) to:nil from:self];
        return;
    }
    if (count == 0 || (mods & NSCommandKeyMask)) {
        [super keyDown:event];
        return;
    }

    NSUInteger current = [selection count] > 0 ? [selection lastIndex] : NSNotFound;
    NSInteger next;
    if (current == NSNotFound) {
        next = 0;
    } else if (c == NSRightArrowFunctionKey) {
        next = (NSInteger)current + 1;
    } else if (c == NSLeftArrowFunctionKey) {
        next = (NSInteger)current - 1;
    } else if (c == NSDownArrowFunctionKey) {
        next = (NSInteger)current + (NSInteger)columns;
    } else if (c == NSUpArrowFunctionKey) {
        next = (NSInteger)current - (NSInteger)columns;
    } else {
        [super keyDown:event];
        return;
    }
    if (next < 0 || next >= (NSInteger)count) {
        return; // 端ではそれ以上動かない
    }
    [selection removeAllIndexes];
    [selection addIndex:(NSUInteger)next];
    anchorIndex = (NSUInteger)next;
    [self scrollIndexToVisible:(NSUInteger)next];
    [self setNeedsDisplay:YES];
}

- (void)scrollIndexToVisible:(NSUInteger)index
{
    [self scrollRectToVisible:NSInsetRect([self cellRectAtIndex:index], 0, -4)];
}

- (void)selectAll:(id)sender
{
    [selection addIndexesInRange:NSMakeRange(0, [entries count])];
    [self setNeedsDisplay:YES];
}

@end
