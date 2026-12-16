// AFBrowserWindowController.h
// Finder のウインドウ1枚分（ツールバー・サイドバー・リスト表示・ステータスバー）

#import "AFCompat.h"

@class AFSidebarController;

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
}

- (id)initWithPath:(NSString *)path;

- (NSString *)currentPath;

// メニューから呼ばれるアクション（レスポンダチェーン経由で、手前のウインドウに届く）
- (IBAction)goBack:(id)sender;
- (IBAction)goForward:(id)sender;
- (IBAction)goToEnclosingFolder:(id)sender;
- (IBAction)goToPlace:(id)sender;           // メニュー項目の representedObject のパスへ
- (IBAction)openSelection:(id)sender;

@end
