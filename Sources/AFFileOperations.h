// AFFileOperations.h
// ファイル操作（新規フォルダ・名称変更・ゴミ箱・複製・コピー＆ペースト）
//
// コピーは Tiger から使える FSPathCopyObjectAsync で行う。実際のコピーは OS が
// 裏のスレッドで進め、終わったらメインスレッドに知らせてくれるので、NAS への
// 大きなコピーでもウインドウが固まらない。

#import "AFCompat.h"

@interface AFFileOperations : NSObject

// folder の中で使われていない名前を返す。使われていれば「名前 2」「名前 3」…
// （拡張子は残す: "写真.jpg" → "写真 2.jpg"）
+ (NSString *)uniqueNameForName:(NSString *)name inFolder:(NSString *)folder;

// 「名称未設定フォルダ」を作って、そのパスを返す。失敗したら nil と errorMessage
+ (NSString *)createNewFolderIn:(NSString *)folder errorMessage:(NSString **)errorMessage;

// 名前を変える。成功したら新しいパス、失敗したら nil と errorMessage
+ (NSString *)renamePath:(NSString *)path toName:(NSString *)newName errorMessage:(NSString **)errorMessage;

// ゴミ箱に入れる。ゴミ箱が使えない場所（NAS など）では、すぐに削除してよいか確認する。
// 何か処理したら YES
+ (BOOL)moveToTrash:(NSArray *)paths;
// 同じだが、自分でゴミ箱に入れたものの [元の場所, ゴミ箱の中の場所] の組を返す（取り消し用）
+ (BOOL)moveToTrash:(NSArray *)paths trashedPairs:(NSArray **)trashedPairs;
// ゴミ箱へ rename() する。入れられなかったものは failed に入る。[元の場所, ゴミ箱の中] の組を返す
+ (NSArray *)trashPaths:(NSArray *)paths failed:(NSMutableArray *)failed;

// paths を folder にコピーする（非同期）。duplicate が YES なら「〜 のコピー」という名前にする。
// 全部終わったら、メインスレッドで [target selector:(NSDictionary *)result] を呼ぶ。
// result: @"paths" = 作られたパスの配列, @"errors" = 失敗したパスの配列, @"folder" = コピー先
+ (void)copyPaths:(NSArray *)paths toFolder:(NSString *)folder duplicate:(BOOL)duplicate
           target:(id)target selector:(SEL)selector;

// paths を folder に移動する（非同期、ドラッグ＆ドロップ用）。同じボリュームなら rename()、
// 別のボリュームならコピーしてから元を消す。結果は copyPaths: と同じ形で、
// さらに @"sourceFolders" = 中身が減ったフォルダの集合, @"move" = YES が入る
+ (void)movePaths:(NSArray *)paths toFolder:(NSString *)folder
           target:(id)target selector:(SEL)selector;

// 2つのパスが同じボリュームにあるか（パスの文字列だけで判断する。ドラッグ中に何度も呼ぶので）
+ (BOOL)path:(NSString *)path isOnSameVolumeAs:(NSString *)otherPath;

// コピー（⌘C）とペースト（⌘V）用のペーストボード
+ (void)writePathsToPasteboard:(NSArray *)paths;
+ (NSArray *)pathsFromPasteboard;

@end

// 取り消し（⌘Z）。記録はアプリで1つ（どのウインドウから操作しても同じ順に戻る）
@interface AFFileOperations (Undo)
+ (NSUndoManager *)undoManager;
// pairs: [[戻す先, 今ある場所], ...]。取り消すと、今ある場所から戻す先へ移す
+ (void)registerUndoMoveBack:(NSArray *)pairs actionName:(NSString *)name;
// 取り消すと paths をゴミ箱に入れる（コピー・複製の取り消し）
+ (void)registerUndoTrashPaths:(NSArray *)paths actionName:(NSString *)name;
@end
