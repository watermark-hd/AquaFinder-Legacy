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
}

- (void)setEntries:(NSArray *)newEntries;

- (NSArray *)selectedEntries;
- (void)selectEntriesWithPaths:(NSSet *)paths;

@end
