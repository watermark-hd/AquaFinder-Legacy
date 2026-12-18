// AFViewOptions.h
// 表示オプション（⌘J）。Snow Leopard の Finder と同じく、表示モードごとに
// テキストサイズやアイコンのサイズを変えられる。値は defaults に保存し、
// 変わったら AFViewOptionsChangedNotification で全ウインドウに知らせる。

#import "AFCompat.h"

extern NSString *const AFViewOptionsChangedNotification;
// ウインドウの表示モードが変わったとき（表示オプションの中身を切り替える）
extern NSString *const AFViewModeDidChangeNotification;

// defaults のキー
extern NSString *const AFIconSizeKey;          // アイコン表示のアイコン（16〜128）
extern NSString *const AFIconTextSizeKey;      // アイコン表示の名前（10〜16）
extern NSString *const AFListTextSizeKey;      // リスト表示（10〜16）
extern NSString *const AFListIconSizeKey;      // リスト表示のアイコン（16 か 32）
extern NSString *const AFColumnTextSizeKey;    // カラム表示（10〜16）
extern NSString *const AFColumnShowIconsKey;   // カラム表示でアイコンを出すか
extern NSString *const AFSidebarTextSizeKey;   // サイドバー（12・14・18。Snow Leopard には無い、大きな画面向け）

CGFloat AFIconViewIconSize(void);
CGFloat AFIconViewTextSize(void);
CGFloat AFListTextSize(void);
CGFloat AFListIconSize(void);
CGFloat AFColumnTextSize(void);
BOOL AFColumnShowsIcons(void);
CGFloat AFSidebarTextSize(void);

// 保存して、全ウインドウに知らせる
void AFSetViewOption(NSString *key, id value);

// 文字の大きさから、1行の高さ
CGFloat AFLineHeightForFont(NSFont *font);

// 表示オプションのパネル（アプリに1枚）
@interface AFViewOptionsPanel : NSObject
{
    NSPanel *panel;
    int shownMode;              // 今パネルに出している表示モード（-1 = まだ）
    NSTextField *iconSizeLabel;
    NSSlider *iconSizeSlider;
}
+ (AFViewOptionsPanel *)sharedPanel;
- (void)toggle;
- (BOOL)isVisible;
@end
