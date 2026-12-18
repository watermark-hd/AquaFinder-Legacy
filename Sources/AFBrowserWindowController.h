// AFBrowserWindowController.h
// Finder のウインドウ1枚分（ツールバー・サイドバー・リスト表示・ステータスバー）

#import "AFCompat.h"

@class AFSidebarController;
@class AFColumnViewController;
@class AFIconView;
@class AFIconLoadRequest;
@class AFSearchOperation;

// 表示モード（ツールバーのボタンの並びと、表示メニューの ⌘1〜⌘3 の順）
enum {
    AFViewModeIcon = 0,
    AFViewModeList = 1,
    AFViewModeColumn = 2
};

@interface AFBrowserWindowController : NSWindowController
{
    NSString *currentPath;
    NSMutableArray *history;        // 戻る/進むの履歴（パスの配列）
    int historyIndex;

    NSArray *entries;               // 今表示している AFFileEntry
    unsigned long long freeBytes;
    int loadGeneration;             // 古い読み込み結果を捨てるための番号
    BOOL loading;
    BOOL windowClosed;

    AFSidebarController *sidebar;
    NSSplitView *splitView;
    NSTableView *listView;
    NSTextField *statusField;
    NSSegmentedControl *navigationControl;
    NSSegmentedControl *viewModeControl;

    int viewMode;
    NSView *contentContainer;               // 右側。表示モードごとに中身を入れ替える
    NSScrollView *listScrollView;
    NSScrollView *iconScrollView;
    AFIconView *iconView;

    NSString *pendingSelectPath;    // 読み込み後に選ぶ項目（新規フォルダ・名称変更のあと）
    BOOL pendingRename;             // 選んだあと、名前の編集を始めるか
    BOOL allowInlineEdit;           // リスト表示の名前の編集を許すのは、名称変更のときだけ

    NSString *sortKey;          // リスト表示の並べ替え: "name" / "date" / "size" / "kind"
    BOOL sortAscending;
    AFColumnViewController *columnView;     // カラム表示に切り替えたときに作る
    AFIconLoadRequest *iconRequest; // 本物のアイコンを裏で作っている最中の依頼
    NSArray *quickLookURLs;
    NSString *watchedPath;          // 変化を監視しているフォルダ（kqueue）
    NSString *displayedPath;        // 今の中身がどのフォルダのものか（読み直しでスクロールを保つ）
    BOOL currentIsNetwork;
    NSSlider *iconSizeSlider;       // ステータスバーの右（アイコン表示のときだけ出す）

    // スプリングローディング（ドラッグ中にフォルダの上で待つと開く）
    NSString *springTarget;         // 今上にいるフォルダ
    NSTimeInterval springHoverStart;
    NSTimer *springTimer;
    NSString *springOrigin;         // 開く前に表示していたフォルダ（ドラッグが終わったら戻る）
    NSString *springOriginRoot;     // カラム表示の一番左の列
    NSTimer *springWatchTimer;      // マウスのボタンが離されたかを見る

    // 検索（⌘F）。AFBrowserWindowController+Search.m
    NSSearchField *searchField;     // ツールバーの右
    NSView *scopeBar;               // 検索中だけ一覧の上に出す（「検索: このMac “フォルダ”」）
    NSSegmentedControl *scopeControl;
    NSSegmentedControl *searchKindControl;
    NSProgressIndicator *searchSpinner;
    NSPopUpButton *searchKindPopup;     // 帯の「種類」（tag が AFSearchKind...）
    NSPopUpButton *searchDatePopup;     // 帯の「最終変更日」（tag が期間）
    CGFloat scopeBarWidth;              // 帯の中身が切れずに収まる幅
    AFSearchOperation *searchOperation;
    BOOL searching;
    NSString *searchFolder;         // 検索を始めたときのフォルダ（「“フォルダ”」の範囲）
    BOOL searchFolderIsNetwork;
    int viewModeBeforeSearch;
}

- (id)initWithPath:(NSString *)path;

- (NSString *)currentPath;

// メニューから呼ばれるアクション（レスポンダチェーン経由で、手前のウインドウに届く）
- (IBAction)goBack:(id)sender;
- (IBAction)goForward:(id)sender;
- (IBAction)goToEnclosingFolder:(id)sender;
- (IBAction)goToPlace:(id)sender;           // メニュー項目の representedObject のパスへ
- (IBAction)openSelection:(id)sender;
- (IBAction)selectViewMode:(id)sender;

// ファイル操作
- (IBAction)newFolder:(id)sender;
- (IBAction)renameSelection:(id)sender;
- (IBAction)duplicateSelection:(id)sender;
- (IBAction)moveSelectionToTrash:(id)sender;
- (IBAction)getInfo:(id)sender;
- (IBAction)toggleQuickLook:(id)sender;
- (IBAction)applyLabel:(id)sender;
- (IBAction)arrangeBy:(id)sender;           // メニュー項目の representedObject が並べ方          // メニュー項目の tag がラベルの番号     // スペースキー・⌘Y
- (IBAction)copy:(id)sender;
- (IBAction)paste:(id)sender;     // メニュー項目の tag が表示モード

@end

// 検索（AFBrowserWindowController+Search.m）
@interface AFBrowserWindowController (Search)
- (IBAction)find:(id)sender;
- (NSSearchField *)searchField;
- (void)buildSearchUI;
- (void)endSearch;
- (BOOL)isSearching;
- (void)updateSearchStatus;
- (void)checkToolbarOverflow;
- (void)updateSearchMinSize;
- (CGFloat)maxSidebarWidthForSplitWidth:(CGFloat)width divider:(CGFloat)divider;
@end
