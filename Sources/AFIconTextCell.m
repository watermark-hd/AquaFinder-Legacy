// AFIconTextCell.m

#import "AFIconTextCell.h"

static const CGFloat kIconSize = 16.0;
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

- (void)drawWithFrame:(NSRect)cellFrame inView:(NSView *)controlView
{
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
