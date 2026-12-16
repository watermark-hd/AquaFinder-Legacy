// AFIconTextCell.h
// 左に16pxのアイコン、右に名前を描くセル（リスト表示の「名前」列とサイドバー用）

#import "AFCompat.h"

@interface AFIconTextCell : NSTextFieldCell
{
    NSImage *icon;
}
- (void)setIcon:(NSImage *)anIcon;
- (NSImage *)icon;
@end
