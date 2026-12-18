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
    NSDate *creationDate;   // 作成日（ローカルだけ。NAS では nil）
    BOOL onNetworkVolume;   // NAS 上なら、アイコンと種類をファイルに触らずに決める
    BOOL isPackage;
    BOOL packageChecked;
    int label;              // Finder のラベル（0 = なし、1〜7）
    BOOL typeIconIsExact;   // 種類ごとの汎用アイコンが本物と同じ（読み込み不要）

    // 表示時に遅れて埋める値
    NSImage *baseIcon;      // 取得したままのアイコン（いろいろな大きさの画像を含む）
    BOOL iconIsFinal;       // baseIcon が本物か（NO なら種類ごとの仮のアイコン）
    int iconPoints;         // 本物のアイコンを何ポイントまでの細かさで作ったか
    NSImage *sizedIcon;     // アイコン表示のサイズを変えたときの大きさ（16・64 以外）
    CGFloat sizedIconSize;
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
- (NSDate *)creationDate;
- (void)setCreationDate:(NSDate *)date;   // 読み込みスレッドから（表示される前に）
- (int)labelIndex;
- (void)setLabelIndex:(int)aLabel;
- (void)setTypeIconIsExact:(BOOL)flag;   // 読み込みスレッドから（表示される前に）

// 中に入れるフォルダか（.app などのパッケージは NO）。メインスレッド専用
- (BOOL)isFolder;

// メインスレッド専用。初回だけ取得してキャッシュする
- (NSImage *)icon;
- (NSImage *)largeIcon;
- (NSString *)kind;

// 本物のアイコンをまだ読んでいないか / 裏で作ったアイコンに差し替える（メインスレッド専用）
- (BOOL)needsIconLoad;
- (void)setLoadedIcon:(NSImage *)image points:(int)points;
// アイコン表示の大きさ（ポイント）のアイコン
- (NSImage *)iconForSize:(CGFloat)points;

// 名前の並べ替え（Finderと同じく大文字小文字を区別せず、数字は数値として比べる）
- (NSComparisonResult)compareByName:(AFFileEntry *)other;
// 並べ替え（同じ値なら名前順）。サイズ順ではフォルダはファイルより前
- (NSComparisonResult)compareByDate:(AFFileEntry *)other;
- (NSComparisonResult)compareByCreationDate:(AFFileEntry *)other;
- (NSComparisonResult)compareBySize:(AFFileEntry *)other;
- (NSComparisonResult)compareByKind:(AFFileEntry *)other;
- (NSComparisonResult)compareByLabel:(AFFileEntry *)other;   // メインスレッド専用（種類を問い合わせる）

@end

// ホームや起動ディスク直下のフォルダ（Desktop、Documents、Applications など）を、
// Finder と同じ日本語の表示名（デスクトップ、書類…）にして並べ直した配列を返す。
// それ以外のフォルダの中身はそのまま返す（NAS などで余計な問い合わせをしないため）。
// メインスレッド専用。
NSArray *AFEntriesWithLocalizedNames(NSArray *entries, NSString *parentPath);

// key は "name" / "date" / "size" / "kind" / "label"。メインスレッド専用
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
    int requiredPoints;             // 何ポイントまでの細かさで作るか
    BOOL finished;
}
- (void)cancel;
- (BOOL)isFinished;     // 全部届け終わったか（取り消した場合も YES）
@end

AFIconLoadRequest *AFLoadIconsInBackground(NSArray *entries, id target, SEL selector);

// アイコン表示のサイズ（ポイント）。64 を超えると、本物のアイコンを 128pt の細かさで作る
void AFSetRequiredIconPoints(int points);

// Finder のラベル（色）。番号は Finder と同じ:
//   0 なし, 1 グレイ, 2 グリーン, 3 パープル, 4 ブルー, 5 イエロー, 6 レッド, 7 オレンジ
// 読み書きは getattrlist / setattrlist（POSIX なのでスレッドから呼べる）
int AFReadLabelAtPath(const char *path);

// 読み込みスレッドで、FinderInfo からラベルを読み、汎用アイコンのままでよいかを決める。
// （カスタムアイコン・エイリアス・クリエータ付きの書類・特別なフォルダなどは本物を読む）
void AFReadFinderInfoForEntry(AFFileEntry *entry, BOOL isSymlink);
BOOL AFWriteLabelAtPath(NSString *path, int label);
NSColor *AFLabelColor(int label);           // 塗りの色（nil ならラベルなし）
NSString *AFLabelName(int label);           // メニューに出す名前
