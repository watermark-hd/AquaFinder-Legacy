// AFSummaryPanel.h
// 「概要を見る」（⌃⌘I）と「インスペクタ」（⌥⌘I）のパネル（Snow Leopard と同じ）。
//   - 概要: 選んだ項目をまとめた情報（件数・合計サイズ・種類・場所・ラベル）
//   - インスペクタ: 1枚だけのパネルが、手前のウインドウの選択に合わせて中身を変える
// フォルダの合計サイズなどディスクに触る処理は、すべて裏のスレッドで行う。

#import "AFCompat.h"

// ラベルを付け替えたとき（ウインドウは描き直す）
extern NSString *const AFLabelsChangedNotification;

@class AFLabelPickerView;

@interface AFSummaryPanelController : NSWindowController
{
    NSArray *entries;           // AFFileEntry
    BOOL isInspector;
    BOOL closed;
    int generation;             // 古い計算結果を捨てるための番号（裏のスレッドも見る）

    NSImageView *iconView;
    NSTextField *titleLabel;
    NSTextField *headerSizeLabel;
    NSTextField *headerDateLabel;
    NSTextField *kindValue;
    NSTextField *sizeValue;
    NSTextField *whereValue;
    NSTextField *createdValue;
    NSTextField *modifiedValue;
    AFLabelPickerView *labelPicker;
}

// 概要のパネルを出す（そのときの選択で固定）
+ (void)showSummaryForEntries:(NSArray *)entries;

// インスペクタ
+ (void)toggleInspector;
+ (BOOL)isInspectorVisible;
+ (void)inspectorShowEntries:(NSArray *)entries;

@end
