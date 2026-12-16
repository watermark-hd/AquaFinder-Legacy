// AFFileEntry.h
// 一覧に並ぶファイル1件分の情報。
// 名前・種類(フォルダか)・サイズ・変更日はバックグラウンドで stat() から作る。
// 「種類」の文字列は、表示されるときにメインスレッドで遅れて取得する。
// アイコンは、まず種類ごとの汎用アイコン（すぐ出せる）を見せておき、本物のアイコンは
// AFLoadIconsInBackground で裏のスレッドで作ってから差し替える。Tiger の iBook では
// NSWorkspace の iconForFile: が1件 15〜60ms かかり、フォルダを開くたびに画面が
// 止まっていたため（AppKit はスレッドから呼べないので、Icon Services で自前で描く）。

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
    BOOL iconIsFinal;       // baseIcon が本物か（NO なら種類ごとの仮のアイコン）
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

// 本物のアイコンをまだ読んでいないか / 裏で作ったアイコンに差し替える（メインスレッド専用）
- (BOOL)needsIconLoad;
- (void)setLoadedIcon:(NSImage *)image;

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

// 本物のアイコンを裏のスレッドで作る。少しずつメインスレッドで entries に反映し、
// そのたびに [target selector:request] を呼ぶ（描き直し用）。
// 別のフォルダに移ったら cancel する。
@interface AFIconLoadRequest : NSObject
{
@public
    NSArray *paths;                 // 読む順（表示の順）
    NSMutableDictionary *entryByPath;
    id target;
    SEL selector;
    BOOL cancelled;
    BOOL highResolution;            // Retina なら倍の大きさの画像も作る
    BOOL finished;
}
- (void)cancel;
- (BOOL)isFinished;     // 全部届け終わったか（取り消した場合も YES）
@end

AFIconLoadRequest *AFLoadIconsInBackground(NSArray *entries, id target, SEL selector);
