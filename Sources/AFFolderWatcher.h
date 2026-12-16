// AFFolderWatcher.h
// フォルダの中身が変わったら知らせてもらう（kqueue。Tiger から使える）。
//
// 以前はウインドウが前に来るたびにフォルダを読み直していた。監視していれば、
// 変化が無いときは何もしなくて済み、他のアプリで増えた・消えたファイルも
// すぐに反映される。
//
// 変化があると、そのフォルダのパスを object にして AFFolderContentsChangedNotification を
// メインスレッドで送る（ファイル操作のあとと同じ知らせなので、受け取る側は1つで済む）。
//
// NAS（ネットワークボリューム）は監視しない。他のMacでの変更は kqueue では
// 届かず、フォルダを開いておくだけでも通信が発生するため。NAS は今までどおり
// ウインドウが前に来たときに読み直す。

#import "AFCompat.h"

@interface AFFolderWatcher : NSObject
{
    int kq;
    NSMutableDictionary *watches;       // パス → [ファイル記述子, 監視している数]
    NSMutableSet *pendingPaths;         // 知らせを少し待っているパス（まとめて1回にする）
    NSLock *lock;
}

+ (AFFolderWatcher *)sharedWatcher;

// 監視を始める・やめる（同じパスを何度 watch してもよい。unwatch と同じ回数で止まる）
- (void)watchPath:(NSString *)path;
- (void)unwatchPath:(NSString *)path;

@end
