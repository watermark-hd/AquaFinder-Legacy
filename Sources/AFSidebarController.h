// AFSidebarController.h
// ウインドウ左側のサイドバー（「デバイス」「場所」）

#import "AFCompat.h"

@class AFSidebarController;

@protocol AFSidebarControllerDelegate
- (void)sidebar:(AFSidebarController *)sidebar didSelectPath:(NSString *)path;
@end

// マウント先のパス（例: /Volumes/192.168.11.1）に対する、本当のボリューム名
// （例: DISK1_PT1）。サイドバーがボリュームを調べたときに登録される。
// 分からなければ nil。メインスレッド専用。
NSString *AFVolumeDisplayName(NSString *mountPath);

// 取り出せるボリューム（起動ディスク以外）のマウント先なら YES。メインスレッド専用。
BOOL AFIsEjectableVolume(NSString *mountPath);

// ボリュームを取り出す（NAS は接続解除）。終わるのを待たずに戻り、
// 失敗したときだけ警告を出す。
void AFEjectVolume(NSString *mountPath);

// サイドバーの「場所」に加える（すでにあるものは加えない）。全ウインドウのサイドバーに反映される。
void AFAddSidebarPlaces(NSArray *paths);

@interface AFSidebarController : NSObject
{
    NSTableView *tableView;
    NSScrollView *scrollView;
    NSMutableArray *items;      // AFSidebarItem（見出し行も含む）
    NSArray *placeItems;        // 「場所」の項目（表示できるものだけ）
    NSArray *lastVolumes;       // 最後に調べたボリューム（AFVolumeInfo）
    NSInteger firstPlaceRow;    // 「場所」の最初の項目の行
    NSString *draggedPlacePath; // サイドバーからドラッグ中の項目
    id delegate;                // retain しない（ウインドウ側が持ち主）
    BOOL suppressSelectionCallback;
    int scanGeneration;
}

- (id)initWithFrame:(NSRect)frame;

- (NSView *)view;
- (void)setDelegate:(id)aDelegate;

// 今いるフォルダに合わせて選択表示を変える（一致する項目がなければ選択なし）
- (void)highlightPath:(NSString *)path;

// ボリュームの一覧を取り直す（マウント／取り出しのとき）
- (void)reloadVolumes;

@end
