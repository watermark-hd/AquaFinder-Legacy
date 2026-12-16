// AFPreviewPanel.h
// Tiger 用の Quick Look（スペースキーで出るプレビュー）。
//
// 10.5 以降は OS の Quick Look パネルを使うが、Tiger には無い。外部アプリ
// （Tiger QuickLook）を毎回起動すると iBook では1秒以上かかり、矢印キーで隣の
// 画像へ移るときに AquaFinder の選択も付いてこない。そこで AquaFinder の中に
// プレビュー用のパネルを持つ。
//
//   - パネルはキー入力を受け取らない。矢印キーはそのまま一覧の選択を動かし、
//     選択が変わったらパネルの中身を差し替える（左右の画像を一瞬で見比べられる）
//   - 画像は裏のスレッドで画面の大きさまで縮小して読み込む（ImageIO）。
//     今見ている画像の前後も先に読んでおくので、矢印キーを押した瞬間に替わる
//   - テキストは中身、PDF は1ページ目、それ以外は大きなアイコンと名前を出す

#import "AFCompat.h"

@class AFFileEntry;
@class AFPreviewView;

@interface AFPreviewController : NSObject
{
    NSPanel *panel;
    AFPreviewView *previewView;
    NSScrollView *textScrollView;
    NSTextView *textView;

    id owner;                           // パネルを開いたウインドウ（retain しない）
    NSString *currentPath;
    AFFileEntry *currentEntry;

    NSMutableDictionary *imageCache;    // パス → NSImage（縮小済み）
    NSMutableArray *cacheOrder;         // 古い順（あふれたら先頭から捨てる）
    NSMutableSet *requestedPaths;       // 読み込みを頼んだパス

    NSConditionLock *queueLock;         // 読み込み待ちの列（裏のスレッドと共有）
    NSMutableArray *queue;
    int maxPixelSize;
}

+ (AFPreviewController *)sharedController;

- (BOOL)isVisible;
- (id)owner;

// entry を表示する。neighbors（表示順に並んだ一覧）の中の前後の画像も先に読んでおく
- (void)showEntry:(AFFileEntry *)entry neighbors:(NSArray *)neighbors owner:(id)anOwner;
- (void)close;

@end
