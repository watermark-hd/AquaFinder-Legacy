// AFInlineNameEditor.h
// アイコンの下・カラムの行の名前を、その場で書き換える（Finder の Return キーと同じ）。
//
// 表示の上に入力欄を重ねて出し、Return か入力欄の外をクリックで確定、esc で取り消す。
// 確定したら [target performSelector:action withObject:新しい名前 withObject:context] を呼ぶ
// （名前が変わっていなければ呼ばない）。

#import "AFCompat.h"

@interface AFInlineNameEditor : NSObject
{
    NSTextField *field;
    NSView *hostView;
    NSString *originalName;
    id target;
    SEL action;
    id context;
    BOOL cancelled;
    BOOL finished;
}

+ (void)editName:(NSString *)name inView:(NSView *)view rect:(NSRect)rect
       multiline:(BOOL)multiline target:(id)target action:(SEL)action context:(id)context;

// 編集中なら確定して終える（表示を入れ替える前などに呼ぶ）
// 次に始める編集の文字の大きさ（表示オプションのテキストサイズ）
+ (void)setFontSize:(CGFloat)size;
+ (void)finishEditing;
+ (BOOL)isEditing;

@end
