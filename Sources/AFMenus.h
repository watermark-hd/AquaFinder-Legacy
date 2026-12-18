// AFMenus.h
// メニューバーと右クリック（コンテキスト）メニューで共通に使う、メニューの部品

#import "AFCompat.h"

// 「ラベル」のサブメニュー（色の丸つき。項目の tag がラベルの番号、アクションは applyLabel:）
NSMenu *AFMakeLabelMenu(void);

// 「整頓順序」のサブメニュー（representedObject が並べ方、アクションは arrangeBy:）。
// withKeys なら ⌃⌘1〜6 のキーも付ける（メニューバー用）
NSMenu *AFMakeArrangeMenu(BOOL withKeys);

// ラベルの色の丸を横に並べたもの（押すと target に action を NSNumber のラベル番号で送る）
@interface AFLabelPickerView : NSView
{
    id target;
    SEL action;
    int current;    // 今のラベル（-1 = ばらばら）
}
- (void)setTarget:(id)aTarget action:(SEL)anAction;
- (void)setCurrentLabel:(int)label;
@end

// 右クリックのメニュー用: 「ラベル:」と色の丸の列を入れた項目（10.5 以降。setView: を使う）
NSMenuItem *AFMakeLabelPickerMenuItem(id target, SEL action, int currentLabel);
