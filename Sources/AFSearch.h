// AFSearch.h
// 検索（⌘F）の中身。探す場所によって2つのやり方を使い分ける。
//
//   - ローカルのディスク: Spotlight（MDQuery。Tiger の 10.4 からある）。名前と中身の文字で探せて速い。
//     Spotlight が何も返さなければ（索引のない外付けディスク、索引をオフにした Mac など）、下のやり方に切り替える。
//   - NAS など Spotlight の索引がない場所: 自前でフォルダをたどって名前で探す。
//     Mac の Finder が NAS の検索で極端に遅いのは、1件ずつ詳しい情報を問い合わせるため。
//     ここでは
//       ・readdir で名前と「フォルダかどうか」だけをまとめて受け取り（1件ずつ問い合わせない）、
//         詳しい情報（サイズ・日付）は名前が合ったものだけ取りに行く
//       ・NAS は返事待ちの時間が長いので、複数のスレッドで別々のフォルダを同時に読む
//       ・見つかったものから順に表示する（浅いフォルダから）
//       ・隠しフォルダ、NAS が作る管理用フォルダ（@eaDir・#recycle など）、アプリの中身は読まない
//     ことで速くしている。

#import "AFCompat.h"
#import <CoreServices/CoreServices.h>

// 種類での絞り込み（検索の帯の「種類」。ポップアップの tag と同じ番号）
enum {
    AFSearchKindAny = 0,
    AFSearchKindApplication,
    AFSearchKindDocument,       // フォルダとアプリケーション以外
    AFSearchKindFolder,
    AFSearchKindImage,
    AFSearchKindMovie,
    AFSearchKindMusic,
    AFSearchKindPDF,
    AFSearchKindText
};

@interface AFSearchOperation : NSObject
{
    NSString *query;
    NSString *scopePath;        // nil なら「このMac」
    BOOL searchContents;        // 名前だけでなく中身の文字も（Spotlight のときだけ）
    BOOL useCrawler;            // 自前でたどる
    BOOL network;               // NAS 上か（アイコンや種類をファイルに触らずに決める）
    id target;                  // retain しない（呼び出し側が持ち主。cancel で切り離す）
    SEL resultsSelector;        // 見つかった AFFileEntry の配列を、少しずつ渡す
    SEL finishedSelector;       // 終わったとき（引数なし）
    BOOL cancelled;
    BOOL finished;
    BOOL limited;               // 見つかりすぎて途中でやめた
    unsigned long resultCount;
    int kindFilter;             // AFSearchKind...
    NSDate *modifiedSince;      // これより後に変更したものだけ（nil なら絞らない）

    // Spotlight
    MDQueryRef mdQuery;
    CFIndex delivered;
    int pendingBuilders;        // 結果から AFFileEntry を作っている裏のスレッドの数

    // 自前でたどる
    NSMutableArray *queue;      // これから読むフォルダ
    NSSet *skipPaths;               // 「このMac」をたどるとき、中を読まないフォルダ
    NSConditionLock *queueLock; // 条件 1 = 読むフォルダがある、0 = ない
    int activeWorkers;
    int runningThreads;
    NSMutableArray *pending;    // 裏で見つけて、まだ画面に渡していないもの
    NSLock *pendingLock;
    NSTimer *flushTimer;
}

// 探し始める。folder が nil なら「このMac」。folderIsNetwork なら自前でたどる
+ (AFSearchOperation *)searchFor:(NSString *)text inFolder:(NSString *)folder
                        contents:(BOOL)contents folderIsNetwork:(BOOL)isNetwork
                          target:(id)aTarget resultsSelector:(SEL)results finishedSelector:(SEL)done;
// 種類と変更日で絞り込む版（kind は AFSearchKind...、since が nil なら日付で絞らない）
+ (AFSearchOperation *)searchFor:(NSString *)text inFolder:(NSString *)folder
                        contents:(BOOL)contents folderIsNetwork:(BOOL)isNetwork
                            kind:(int)kind modifiedSince:(NSDate *)since
                          target:(id)aTarget resultsSelector:(SEL)results finishedSelector:(SEL)done;

- (void)cancel;
- (BOOL)isFinished;
- (BOOL)isLimited;
- (BOOL)usesCrawler;

@end
