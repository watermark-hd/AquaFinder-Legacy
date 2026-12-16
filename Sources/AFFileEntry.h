// AFFileEntry.h
// 一覧に並ぶファイル1件分の情報。
// 名前・種類(フォルダか)・サイズ・変更日はバックグラウンドで stat() から作る。
// アイコンと「種類」の文字列は、表示されるときにメインスレッドで遅れて取得する
// （古いOSの AppKit / LaunchServices はスレッドから呼ぶのが安全でないため）。

#import "AFCompat.h"

@interface AFFileEntry : NSObject
{
    NSString *path;
    NSString *name;
    BOOL isDirectory;
    unsigned long long size;
    NSDate *modificationDate;
    BOOL onNetworkVolume;   // NAS 上なら、アイコンと種類をファイルに触らずに決める
    BOOL isPackage;
    BOOL packageChecked;

    // 表示時に遅れて埋める値
    NSImage *baseIcon;      // 取得したままのアイコン（いろいろな大きさの画像を含む）
    NSImage *icon;          // 16px（リスト・カラム表示）
    NSImage *largeIcon;     // 64px（アイコン表示）
    NSString *kind;
}

- (id)initWithPath:(NSString *)aPath name:(NSString *)aName isDirectory:(BOOL)dir
              size:(unsigned long long)aSize modificationDate:(NSDate *)date
   onNetworkVolume:(BOOL)network;

- (NSString *)path;
- (NSString *)name;
- (void)setName:(NSString *)aName;
- (BOOL)isDirectory;
- (unsigned long long)size;
- (NSDate *)modificationDate;

// 中に入れるフォルダか（.app などのパッケージは NO）。メインスレッド専用
- (BOOL)isFolder;

// メインスレッド専用。初回だけ取得してキャッシュする
- (NSImage *)icon;
- (NSImage *)largeIcon;
- (NSString *)kind;

// 名前の並べ替え（Finderと同じく大文字小文字を区別せず、数字は数値として比べる）
- (NSComparisonResult)compareByName:(AFFileEntry *)other;
// 並べ替え（同じ値なら名前順）。サイズ順ではフォルダはファイルより前
- (NSComparisonResult)compareByDate:(AFFileEntry *)other;
- (NSComparisonResult)compareBySize:(AFFileEntry *)other;
- (NSComparisonResult)compareByKind:(AFFileEntry *)other;   // メインスレッド専用（種類を問い合わせる）

@end

// ホームや起動ディスク直下のフォルダ（Desktop、Documents、Applications など）を、
// Finder と同じ日本語の表示名（デスクトップ、書類…）にして並べ直した配列を返す。
// それ以外のフォルダの中身はそのまま返す（NAS などで余計な問い合わせをしないため）。
// メインスレッド専用。
NSArray *AFEntriesWithLocalizedNames(NSArray *entries, NSString *parentPath);

// key は "name" / "date" / "size" / "kind"。メインスレッド専用
NSArray *AFSortEntries(NSArray *entries, NSString *key, BOOL ascending);
