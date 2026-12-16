// AFRenameSheet.h
// 名前を入力するシート（アイコン表示・カラム表示の名称変更用。
// リスト表示では行の中で直接編集する）

#import "AFCompat.h"

@interface AFRenameSheet : NSObject
{
    NSPanel *panel;
    NSTextField *field;
    id target;
    SEL selector;
    id context;
}

// window にシートを出す。OK なら [target selector:newName context:context] を呼ぶ
// （selector は 2 引数: - (void)renameSheetDidEnd:(NSString *)newName context:(id)context）
+ (void)beginWithName:(NSString *)name forWindow:(NSWindow *)window
               target:(id)target selector:(SEL)selector context:(id)context;

@end
