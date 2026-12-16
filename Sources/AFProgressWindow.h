// AFProgressWindow.h
// コピー・移動の進み具合を出すウインドウ（Snow Leopard の Finder の「コピー」ウインドウ）。
//
// 1つのウインドウに、進行中の処理ごとに1行（アイコン・「〜を〜にコピー中」・
// 進み具合のバー・「12.3 MB / 120 MB - 残り約 30 秒」・停止ボタン）を並べる。
// すぐ終わる処理でちらつかないよう、行は 0.5 秒たってもまだ続いているときだけ出す。

#import "AFCompat.h"

@interface AFProgressRow : NSView
{
    NSImageView *iconView;
    NSTextField *titleField;
    NSProgressIndicator *bar;
    NSTextField *detailField;
    NSButton *stopButton;
    id target;          // 停止ボタンを押したときに知らせる相手（retain しない）
    SEL stopAction;
}

- (void)setIcon:(NSImage *)icon;
- (void)setTitle:(NSString *)title;
- (void)setDetail:(NSString *)detail;
// fraction は 0〜1。負の値なら「準備中」（動き続けるバー）
- (void)setFraction:(double)fraction;

@end

@interface AFProgressWindow : NSObject
{
    NSPanel *panel;
    NSView *rowContainer;
    NSMutableArray *rows;           // 表示している行
    NSMutableArray *pendingRows;    // 0.5 秒待っている行
}

+ (AFProgressWindow *)sharedWindow;

// 行を追加する（0.5 秒後に、まだ消されていなければ表示される）
- (AFProgressRow *)addRowWithTarget:(id)target stopAction:(SEL)action;
- (void)removeRow:(AFProgressRow *)row;

@end
