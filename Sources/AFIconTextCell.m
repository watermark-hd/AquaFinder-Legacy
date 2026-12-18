// AFIconTextCell.m

#import "AFIconTextCell.h"

static const CGFloat kIconPadding = 3.0;

@implementation AFIconTextCell

- (id)copyWithZone:(NSZone *)zone
{
    AFIconTextCell *cell = (AFIconTextCell *)[super copyWithZone:zone];
    // 古いOSの NSCell のコピーはインスタンス変数をそのまま複写するので、
    // retain し直した値で上書きしておく
    cell->icon = [icon retain];
    return cell;
}

- (void)dealloc
{
    [icon release];
    [super dealloc];
}

- (void)setIcon:(NSImage *)anIcon
{
    if (anIcon != icon) {
        [icon release];
        icon = [anIcon retain];
    }
}

- (NSImage *)icon
{
    return icon;
}

- (void)setShowsEject:(BOOL)flag
{
    showsEject = flag;
}

- (void)setIconSize:(CGFloat)size
{
    iconSize = size;
}

- (void)setLeftInset:(CGFloat)inset
{
    leftInset = inset;
}

+ (NSRect)ejectRectForFrame:(NSRect)cellFrame
{
    return NSMakeRect(NSMaxX(cellFrame) - 22.0, cellFrame.origin.y, 22.0, cellFrame.size.height);
}

// 取り出しの記号（上向きの三角と、その下の横棒）
static void AFDrawEjectGlyph(NSRect area, BOOL flipped, NSColor *color)
{
    CGFloat w = 10.0;
    CGFloat x = floor(NSMidX(area) - w / 2.0);
    CGFloat top = floor(NSMidY(area) - 5.0);   // 上下が反転した座標系での上端
    NSBezierPath *triangle = [NSBezierPath bezierPath];
    NSRect bar;
    if (flipped) {
        [triangle moveToPoint:NSMakePoint(x + w / 2.0, top)];
        [triangle lineToPoint:NSMakePoint(x + w, top + 6.0)];
        [triangle lineToPoint:NSMakePoint(x, top + 6.0)];
        bar = NSMakeRect(x, top + 8.0, w, 2.0);
    } else {
        CGFloat t = NSMaxY(area) - (top - area.origin.y);
        [triangle moveToPoint:NSMakePoint(x + w / 2.0, t)];
        [triangle lineToPoint:NSMakePoint(x + w, t - 6.0)];
        [triangle lineToPoint:NSMakePoint(x, t - 6.0)];
        bar = NSMakeRect(x, t - 10.0, w, 2.0);
    }
    [triangle closePath];
    [color set];
    [triangle fill];
    NSRectFill(bar);
}

- (void)drawWithFrame:(NSRect)cellFrame inView:(NSView *)controlView
{
    if (showsEject) {
        NSRect ejectRect = [AFIconTextCell ejectRectForFrame:cellFrame];
        NSColor *color = [self isHighlighted] ? [NSColor whiteColor]
                                              : [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
        AFDrawEjectGlyph(ejectRect, [controlView isFlipped], color);
        cellFrame.size.width -= ejectRect.size.width;
    }
    cellFrame.origin.x += leftInset;
    cellFrame.size.width -= leftInset;
    CGFloat kIconSize = iconSize > 0 ? iconSize : 16.0;
    if (icon != nil) {
        NSRect iconRect = NSMakeRect(cellFrame.origin.x + kIconPadding,
                                     cellFrame.origin.y + floor((cellFrame.size.height - kIconSize) / 2.0),
                                     kIconSize, kIconSize);
        if ([icon respondsToSelector:@selector(drawInRect:fromRect:operation:fraction:respectFlipped:hints:)]) {
            // 10.6 以降
            [icon drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositeSourceOver
                    fraction:1.0 respectFlipped:YES hints:nil];
        } else {
            // 10.4 / 10.5: 表は上下が反転した座標系なので、画像も反転させて描く
            [icon setFlipped:[controlView isFlipped]];
            [icon drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
        }
        CGFloat offset = kIconPadding + kIconSize + 4.0;
        cellFrame.origin.x += offset;
        cellFrame.size.width -= offset;
    }
    [super drawWithFrame:cellFrame inView:controlView];
}

@end
