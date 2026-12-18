// AFColumnViewController.h
// カラム表示（NSBrowser）。Snow Leopard の Finder のカラム表示と同じ仕組み。
//
// NSBrowser は「この列に何行あるか」をその場で聞いてくるが、NAS ではフォルダを
// 読むのに時間がかかる。そこで、まだ読んでいないフォルダはいったん 0 行と答えて
// 裏で読み込み、読み終わったらその列だけ描き直す。

#import "AFCompat.h"

@class AFColumnViewController;

@protocol AFColumnViewControllerDelegate
// 選択や列の中身が変わったとき（タイトルやステータスバーの更新用）
- (void)columnViewDidChange:(AFColumnViewController *)columnView;
@end

@interface AFColumnViewController : NSObject
{
    NSBrowser *browser;
    NSString *rootPath;
    NSMutableDictionary *listings;          // パス → AFFileEntry の配列
    NSMutableDictionary *freeBytesByPath;   // パス → 空き容量
    NSMutableSet *pendingPaths;             // 読み込み中のパス
    id delegate;                            // retain しない
    BOOL invalidated;
    NSMutableArray *iconRequests;           // アイコンを裏で作っている依頼
    NSMutableSet *watchedPaths;             // 変化を監視している列のフォルダ（kqueue）
    CGFloat textSize;                       // 文字の大きさ（表示オプション）
    BOOL showsIcons;                        // アイコンを出すか（表示オプション）
}

- (id)initWithFrame:(NSRect)frame;
- (NSView *)view;
- (void)setDelegate:(id)aDelegate;

// 一番左の列に表示するフォルダ（サイドバーなどで移動したとき）
- (void)setRootPath:(NSString *)path;

- (NSArray *)selectedEntries;

// 選んでいる項目が並んでいる列の中身（Quick Look で前後を先に読む用）
- (NSArray *)entriesOfSelectedColumn;

// 選んでいる項目が1つなら、その列（NSMatrix）と行。名前をその場で編集する用
- (NSMatrix *)matrixOfSingleSelection:(NSInteger *)row;

// 列（NSMatrix）が表示しているフォルダ（ドロップ先を決める用）
- (NSString *)folderPathForMatrix:(NSMatrix *)matrix;
// ドロップの判断と処理を任せる相手（ウインドウコントローラ）
- (id)delegate;

// 一番右の列に表示しているフォルダと、その中身の数・空き容量（ステータスバー用）
- (NSString *)deepestFolderPath;
- (NSUInteger)deepestFolderItemCount;
- (unsigned long long)deepestFolderFreeBytes;

// path のフォルダを選んで、その中身の列を開く（スプリングローディング用）。
// 今の一番左の列より上なら、そこを一番左にする
- (void)revealFolder:(NSString *)path;

// そのフォルダだけ読み直す（ファイル操作のあと）
- (void)refreshFolder:(NSString *)path;

// 読み込み済みの中身を捨てて、今の選択を保ったまま読み直す
- (void)reload;

// 表示オプション（文字の大きさ・アイコンの有無）を変える
- (void)setTextSize:(CGFloat)size showsIcons:(BOOL)flag;
- (CGFloat)textSize;

// ウインドウを閉じるときに呼ぶ（以後の読み込み結果を無視する）
- (void)invalidate;

@end
