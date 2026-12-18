// AFIconView.h
// アイコン表示。64px のアイコンと名前を格子状に並べて描く。
//
// 10.5 の NSCollectionView は Tiger に無く、現行のものとも作りが違うので、
// どの OS でも同じに動くよう自前で描く。描くのは画面に見えている範囲だけ。

#import "AFCompat.h"

@interface AFIconView : NSView
{
    NSArray *entries;               // AFFileEntry の配列
    NSMutableIndexSet *selection;
    NSUInteger anchorIndex;         // shift クリックの起点
    NSUInteger columns;             // 1行に並ぶ数（幅から計算する）

    id delegate;                    // ドロップの処理を任せる相手（retain しない）
    NSUInteger dropIndex;           // ドラッグ中、落とし先として強調しているフォルダ
    NSEvent *mouseDownEvent;        // ドラッグを始めるかもしれないクリック
    NSUInteger clickedIndex;        // そのときクリックした項目
    BOOL dragStarted;
    CGFloat iconSize;               // アイコンの大きさ（ポイント）。スライダーで変える
    CGFloat textSize;               // 名前の文字の大きさ（表示オプション）
}

- (void)setDelegate:(id)aDelegate;
- (void)setEntries:(NSArray *)newEntries;

- (NSArray *)selectedEntries;
- (void)selectEntriesWithPaths:(NSSet *)paths;
- (void)scrollSelectionToVisible;
- (CGFloat)iconSize;
- (void)setTextSize:(CGFloat)size;
- (CGFloat)textSize;
// 名前をその場で編集するときの入力欄の位置（名前の部分を、セルの幅いっぱいに広げたもの）
- (NSRect)nameEditingRectForIndex:(NSUInteger)index;
- (void)setIconSize:(CGFloat)size;

@end
