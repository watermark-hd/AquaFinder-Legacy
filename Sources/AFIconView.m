// AFIconView.m

#import "AFIconView.h"
#import "AFFileEntry.h"
#import "AFDragDrop.h"
#import "AFViewOptions.h"

static const CGFloat kTopMargin = 8.0;
static const CGFloat kMinCellWidth = 104.0;   // 12pt で名前が2行入る幅（文字の大きさに比例させる）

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
- (NSRect)iconRectInCell:(NSRect)cell;
- (NSUInteger)indexAtPoint:(NSPoint)point;
- (void)scrollIndexToVisible:(NSUInteger)index;
- (void)selectionChanged;
@end

// アイコンを描く。Tiger の NSImage には respectFlipped: が無いので、描き先が
// 上下反転しているかどうかを自分で合わせる。
static void AFDrawIcon(NSImage *image, NSRect rect, BOOL flippedContext, CGFloat fraction)
{
    if ([image respondsToSelector:@selector(drawInRect:fromRect:operation:fraction:respectFlipped:hints:)]) {
        [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver
                 fraction:fraction respectFlipped:YES hints:nil];
    } else {
        [image setFlipped:flippedContext];
        [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:fraction];
    }
}

@implementation AFIconView

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        entries = [[NSArray alloc] init];
        selection = [[NSMutableIndexSet alloc] init];
        anchorIndex = NSNotFound;
        dropIndex = NSNotFound;
        clickedIndex = NSNotFound;
        columns = 1;
        iconSize = 64;
        textSize = 12;
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    }
    return self;
}

- (void)dealloc
{
    [mouseDownEvent release];
    [entries release];
    [selection release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }        // 上から下へ並べる
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }

- (NSFont *)labelFont
{
    return [NSFont systemFontOfSize:textSize];
}

// アイコンの下の名前（2行）の分の高さ
- (CGFloat)labelArea
{
    return AFLineHeightForFont([self labelFont]) * 2 + 10;   // アイコンの上下の余白 4+5 と下の余白
}

- (CGFloat)cellWidth
{
    CGFloat minimum = floor(kMinCellWidth * textSize / 12.0);
    CGFloat width = iconSize + [self labelArea];
    return width > minimum ? width : minimum;
}

- (CGFloat)cellHeight
{
    return iconSize + [self labelArea];
}

- (void)setTextSize:(CGFloat)size
{
    if (size == textSize) return;
    textSize = size;
    [self recalculateLayout];
    [self scrollSelectionToVisible];
    [self setNeedsDisplay:YES];
}

- (CGFloat)textSize
{
    return textSize;
}

- (CGFloat)iconSize
{
    return iconSize;
}

- (void)setIconSize:(CGFloat)size
{
    if (size < 16) size = 16;
    if (size == iconSize) return;
    // 選択中の項目が見えたままになるよう、描き直したあとでスクロールし直す
    iconSize = size;
    [self recalculateLayout];
    [self scrollSelectionToVisible];
    [self setNeedsDisplay:YES];
}

- (NSRect)nameEditingRectForIndex:(NSUInteger)index
{
    NSRect cell = [self cellRectAtIndex:index];
    NSRect iconRect = [self iconRectInCell:cell];
    NSFont *font = [self labelFont];
    CGFloat lineHeight = AFLineHeightForFont(font);
    return NSMakeRect(cell.origin.x + 2, NSMaxY(iconRect) + 3, cell.size.width - 4, lineHeight * 2 + 6);
}

- (void)setDelegate:(id)aDelegate
{
    delegate = aDelegate;
}

- (void)selectionChanged
{
    if ([delegate respondsToSelector:@selector(iconViewSelectionDidChange:)]) {
        [delegate iconViewSelectionDidChange:self];
    }
}

- (void)setEntries:(NSArray *)newEntries
{
    if (newEntries != entries) {
        [entries release];
        entries = [newEntries retain];
    }
    [selection removeAllIndexes];
    anchorIndex = NSNotFound;
    dropIndex = NSNotFound;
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
    NSUInteger newColumns = (NSUInteger)floor(visible.width / [self cellWidth]);
    if (newColumns < 1) newColumns = 1;
    columns = newColumns;

    NSUInteger rows = ([entries count] + columns - 1) / columns;
    CGFloat height = kTopMargin + rows * [self cellHeight];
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
    CGFloat spare = totalWidth - columns * [self cellWidth];
    CGFloat gap = (columns > 0) ? spare / columns : 0;
    NSUInteger row = index / columns;
    NSUInteger column = index % columns;
    return NSMakeRect(floor(gap / 2 + column * ([self cellWidth] + gap)),
                      kTopMargin + row * [self cellHeight],
                      [self cellWidth], [self cellHeight]);
}

- (NSRect)iconRectInCell:(NSRect)cell
{
    return NSMakeRect(NSMidX(cell) - iconSize / 2, cell.origin.y + 4, iconSize, iconSize);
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
    NSFont *font = [self labelFont];
    BOOL focused = ([[self window] firstResponder] == self) && [[self window] isKeyWindow];

    NSUInteger count = [entries count];
    NSUInteger i;
    for (i = 0; i < count; i++) {
        NSRect cell = [self cellRectAtIndex:i];
        if (!NSIntersectsRect(cell, dirtyRect)) continue;

        AFFileEntry *entry = [entries objectAtIndex:i];
        BOOL selected = [selection containsIndex:i];
        NSRect iconRect = [self iconRectInCell:cell];

        // 選択中: アイコンの後ろに薄いグレーの角丸。ドラッグの落とし先は濃いめ
        if (i == dropIndex) {
            [[NSColor colorWithCalibratedWhite:0.0 alpha:0.28] set];
            [AFRoundedRectPath(NSInsetRect(iconRect, -4, -4), 5) fill];
        } else if (selected) {
            [[NSColor colorWithCalibratedWhite:0.0 alpha:0.12] set];
            [AFRoundedRectPath(NSInsetRect(iconRect, -4, -4), 5) fill];
        }

        AFDrawIcon([entry iconForSize:iconSize], iconRect, YES, 1.0);

        // 名前（最大2行）
        NSColor *textColor = selected ? [NSColor whiteColor] : [NSColor blackColor];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            font, NSFontAttributeName, textColor, NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
        NSString *name = [entry name];
        CGFloat maxTextWidth = [self cellWidth] - 8;
        CGFloat lineHeight = AFLineHeightForFont(font);
        CGFloat textWidth = ceil([name sizeWithAttributes:attrs].width) + 2;
        BOOL twoLines = textWidth > maxTextWidth;
        CGFloat labelWidth = twoLines ? maxTextWidth : textWidth;
        NSRect textRect = NSMakeRect(NSMidX(cell) - labelWidth / 2, NSMaxY(iconRect) + 5,
                                     labelWidth, lineHeight * (twoLines ? 2 : 1));

        // ラベルの色: 選んでいないときは名前の後ろをラベルの色の角丸に（Snow Leopard と同じ）
        NSColor *label = AFLabelColor([entry labelIndex]);
        if (label != nil && !selected) {
            [label set];
            [AFRoundedRectPath(NSInsetRect(textRect, -4, -1), 7) fill];
        }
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

// 右クリック: その項目を選んでから（選んでいなければ）メニューを出す。何もないところなら選択解除
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    [[self window] makeFirstResponder:self];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger index = [self indexAtPoint:point];
    if (index == NSNotFound) {
        if ([selection count] > 0) {
            [selection removeAllIndexes];
            anchorIndex = NSNotFound;
            [self setNeedsDisplay:YES];
            [self selectionChanged];
        }
    } else if (![selection containsIndex:index]) {
        [selection removeAllIndexes];
        [selection addIndex:index];
        anchorIndex = index;
        [self setNeedsDisplay:YES];
        [self selectionChanged];
    }
    return [delegate contextMenuForView:self];
}

- (void)mouseDown:(NSEvent *)event
{
    // control-クリックは右クリックと同じ（1ボタンのマウスやトラックパッド）
    if ([event modifierFlags] & NSControlKeyMask) {
        NSMenu *menu = [self menuForEvent:event];
        if (menu != nil) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    [[self window] makeFirstResponder:self];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger index = [self indexAtPoint:point];
    NSUInteger mods = [event modifierFlags];

    [mouseDownEvent release];
    mouseDownEvent = nil;
    clickedIndex = NSNotFound;
    dragStarted = NO;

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
        // ここからドラッグが始まるかもしれない
        mouseDownEvent = [event retain];
        clickedIndex = index;
    }
    [self setNeedsDisplay:YES];
    [self selectionChanged];
}

- (void)mouseUp:(NSEvent *)event
{
    // 複数選んでいる中の1つを（ドラッグせずに）クリックしたら、それだけを選ぶ（Finder と同じ）
    if (mouseDownEvent != nil && !dragStarted && clickedIndex != NSNotFound && [selection count] > 1) {
        [selection removeAllIndexes];
        [selection addIndex:clickedIndex];
        [self setNeedsDisplay:YES];
        [self selectionChanged];
    }
    [mouseDownEvent release];
    mouseDownEvent = nil;
    clickedIndex = NSNotFound;
}

// ---------------------------------------------------------------------------
// ドラッグ元

- (void)mouseDragged:(NSEvent *)event
{
    if (mouseDownEvent == nil || dragStarted) return;
    NSPoint start = [mouseDownEvent locationInWindow];
    NSPoint now = [event locationInWindow];
    if (fabs(now.x - start.x) < 4 && fabs(now.y - start.y) < 4) return;
    dragStarted = YES;

    NSArray *selected = [self selectedEntries];
    if ([selected count] == 0) return;

    // ドラッグの絵: 見えている選択中のアイコンを半透明で並べたもの
    NSRect visible = [self visibleRect];
    NSRect bounds = NSZeroRect;
    NSUInteger index = [selection firstIndex];
    while (index != NSNotFound) {
        NSRect iconRect = [self iconRectInCell:[self cellRectAtIndex:index]];
        if (NSIntersectsRect(iconRect, visible)) {
            bounds = NSIsEmptyRect(bounds) ? iconRect : NSUnionRect(bounds, iconRect);
        }
        index = [selection indexGreaterThanIndex:index];
    }
    if (NSIsEmptyRect(bounds)) {
        bounds = [self iconRectInCell:[self cellRectAtIndex:clickedIndex]];
    }
    NSImage *dragImage = [[[NSImage alloc] initWithSize:bounds.size] autorelease];
    [dragImage lockFocus];
    index = [selection firstIndex];
    while (index != NSNotFound) {
        NSRect iconRect = [self iconRectInCell:[self cellRectAtIndex:index]];
        if (NSIntersectsRect(iconRect, bounds)) {
            // 画像の中は上下が反転していない座標
            NSRect r = NSMakeRect(iconRect.origin.x - bounds.origin.x,
                                  NSMaxY(bounds) - NSMaxY(iconRect),
                                  iconRect.size.width, iconRect.size.height);
            AFDrawIcon([[entries objectAtIndex:index] iconForSize:iconSize], r, NO, 0.6);
        }
        index = [selection indexGreaterThanIndex:index];
    }
    [dragImage unlockFocus];

    NSPasteboard *pboard = [NSPasteboard pasteboardWithName:NSDragPboard];
    [pboard declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [pboard setPropertyList:[selected valueForKey:@"path"] forType:NSFilenamesPboardType];

    // 上下反転したビューでは、絵の左下の点を渡す
    NSPoint origin = NSMakePoint(bounds.origin.x, NSMaxY(bounds));
    NSEvent *downEvent = [[mouseDownEvent retain] autorelease];
    [self dragImage:dragImage at:origin offset:NSZeroSize event:downEvent
         pasteboard:pboard source:self slideBack:YES];
    [mouseDownEvent release];
    mouseDownEvent = nil;
}

- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)isLocal
{
    return AFDragSourceOperations;
}

// ---------------------------------------------------------------------------
// ドロップ先

- (NSString *)dropFolderAtPoint:(NSPoint)windowPoint info:(id <NSDraggingInfo>)info
                       operation:(NSDragOperation *)operation index:(NSUInteger *)outIndex
{
    NSPoint point = [self convertPoint:windowPoint fromView:nil];
    NSUInteger index = [self indexAtPoint:point];
    *outIndex = NSNotFound;
    if (index != NSNotFound) {
        AFFileEntry *entry = [entries objectAtIndex:index];
        if ([entry isFolder]) {
            NSDragOperation op = [delegate dragOperationForDrop:info toFolder:[entry path]];
            if (op != NSDragOperationNone) {
                *outIndex = index;
                *operation = op;
                [delegate springLoadHover:[entry path]];
                return [entry path];
            }
        }
    }
    [delegate springLoadHover:nil];
    // フォルダの上でなければ、今のフォルダに落とす
    *operation = [delegate dragOperationForDrop:info toFolder:nil];
    return nil;
}

- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)info
{
    NSDragOperation op = NSDragOperationNone;
    NSUInteger index;
    [self dropFolderAtPoint:[info draggingLocation] info:info operation:&op index:&index];
    if (index != dropIndex) {
        dropIndex = index;
        [self setNeedsDisplay:YES];
    }
    return op;
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)info
{
    return [self draggingUpdated:info];
}

- (void)draggingExited:(id <NSDraggingInfo>)info
{
    [delegate springLoadHover:nil];
    dropIndex = NSNotFound;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)info
{
    NSDragOperation op = NSDragOperationNone;
    NSUInteger index;
    NSString *folder = [self dropFolderAtPoint:[info draggingLocation] info:info operation:&op index:&index];
    dropIndex = NSNotFound;
    [self setNeedsDisplay:YES];
    if (op == NSDragOperationNone) return NO;
    return [delegate performDrop:info toFolder:folder];
}

- (void)concludeDragOperation:(id <NSDraggingInfo>)info
{
    dropIndex = NSNotFound;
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
    if (c == ' ' && mods == 0) {
        // スペースで Quick Look
        [NSApp sendAction:@selector(toggleQuickLook:) to:nil from:self];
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
    [self selectionChanged];
}

- (void)scrollIndexToVisible:(NSUInteger)index
{
    [self scrollRectToVisible:NSInsetRect([self cellRectAtIndex:index], 0, -4)];
}

- (void)scrollSelectionToVisible
{
    if ([selection count] > 0) {
        [self scrollIndexToVisible:[selection firstIndex]];
    }
}

- (void)selectAll:(id)sender
{
    [selection addIndexesInRange:NSMakeRange(0, [entries count])];
    [self setNeedsDisplay:YES];
    [self selectionChanged];
}

@end
