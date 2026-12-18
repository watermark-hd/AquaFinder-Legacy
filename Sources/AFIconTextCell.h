// AFIconTextCell.h
// 左に16pxのアイコン、右に名前を描くセル（リスト表示の「名前」列とサイドバー用）

#import "AFCompat.h"

@interface AFIconTextCell : NSTextFieldCell
{
    NSImage *icon;
    BOOL showsEject;
    CGFloat leftInset;
    CGFloat iconSize;   // アイコンの大きさ（0 なら 16）  // 左端の余白（サイドバーで字下げに使う。リスト表示では 0）    // 右端に取り出しボタン（⏏）を描く（サイドバー用）
}
- (void)setIcon:(NSImage *)anIcon;
- (NSImage *)icon;
- (void)setShowsEject:(BOOL)flag;
- (void)setLeftInset:(CGFloat)inset;
- (void)setIconSize:(CGFloat)size;
// セルの枠の中で、取り出しボタンが占める四角形
+ (NSRect)ejectRectForFrame:(NSRect)cellFrame;
@end
