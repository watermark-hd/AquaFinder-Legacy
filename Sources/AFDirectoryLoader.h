// AFDirectoryLoader.h
// フォルダの中身をバックグラウンドのスレッドで読み込む。
//
// NAS などの遅いボリュームでもウインドウが固まらないよう、ディスクに触る処理
// （readdir / stat / statfs）はすべてこのスレッドで行う。
// Swift版で「NASを開くと重い」「情報を見るでレインボー」が起きた原因は、
// こうした処理をメインスレッドでしていたこと。最初からそれを避ける。

#import "AFCompat.h"

// 読み込み結果。メインスレッドで target の selector に渡される
@interface AFDirectoryListing : NSObject
{
@public
    NSString *path;
    int generation;
    NSArray *entries;           // AFFileEntry の配列（名前順）
    unsigned long long freeBytes;
    BOOL succeeded;
    BOOL onNetworkVolume;
}
- (NSString *)path;
- (int)generation;
- (NSArray *)entries;
- (unsigned long long)freeBytes;
- (BOOL)succeeded;
- (BOOL)onNetworkVolume;     // NAS などか（フォルダの監視をしない・ラベルを読まない）
@end

@interface AFDirectoryLoader : NSObject

// path の中身を別スレッドで読み、終わったらメインスレッドで
// [target selector:(AFDirectoryListing *)listing] を呼ぶ。
// generation はそのまま結果に入るので、古い結果を捨てる判定に使う。
+ (void)loadPath:(NSString *)path generation:(int)generation
          target:(id)target selector:(SEL)selector;

@end
