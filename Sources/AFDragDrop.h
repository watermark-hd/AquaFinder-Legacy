// AFDragDrop.h
// ドラッグ＆ドロップで、表示（リスト・アイコン・サイドバー）とウインドウコントローラの
// あいだでやりとりするための取り決め。
//
// どの表示も「どのフォルダに落とそうとしているか」だけを決めて、コピーか移動か・
// 落とせるかどうかの判断と実際の処理は、ウインドウコントローラにまとめて任せる。

#import "AFCompat.h"

// ドラッグ元として許す操作（コピー・移動。⌘ドラッグは Generic で来る）
#define AFDragSourceOperations (NSDragOperationCopy | NSDragOperationMove | NSDragOperationGeneric)

@interface NSObject (AFDropHandler)
// folder に落としたらどうなるか（NSDragOperationNone なら落とせない）。folder が nil なら今のフォルダ
- (NSDragOperation)dragOperationForDrop:(id <NSDraggingInfo>)info toFolder:(NSString *)folder;
// 実際にコピー／移動を始める
- (BOOL)performDrop:(id <NSDraggingInfo>)info toFolder:(NSString *)folder;
// アイコン表示の選択が変わった（Quick Look の表示を追いかける用）
- (void)iconViewSelectionDidChange:(id)iconView;
// スプリングローディング: ドラッグ中にフォルダの上にいる（nil ならフォルダの上ではない）。
// しばらくそのままなら、そのフォルダをこのウインドウで開く
- (void)springLoadHover:(NSString *)folder;
// 右クリック（control-クリック・2本指タップ）のメニュー。選択はビューの側で済ませてから呼ぶ
- (NSMenu *)contextMenuForView:(id)view;
@end

// ドラッグされているファイルのパス（ファイル以外なら空の配列）
NSArray *AFPathsFromDraggingInfo(id <NSDraggingInfo> info);
