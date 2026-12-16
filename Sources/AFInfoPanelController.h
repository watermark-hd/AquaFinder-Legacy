// AFInfoPanelController.h
// 「情報を見る」（⌘I）のパネル
//
// Swift 版では NAS のファイルの情報をメインスレッドで集めていてレインボーが出た。
// ここでは最初から、ディスクに触る処理（stat・作成日・フォルダの合計サイズ）を
// すべて裏のスレッドで行い、パネルはすぐに出して値はあとから埋める。

#import "AFCompat.h"

// フォルダの中身が変わったときに流す通知（object はそのフォルダのパス）。
// 開いているウインドウは、そのフォルダを表示していれば読み直す。
extern NSString * const AFFolderContentsChangedNotification;

@class AFFileEntry;

@interface AFInfoPanelController : NSWindowController
{
    NSString *path;
    AFFileEntry *entry;
    BOOL closed;
    BOOL isFolder;
    int ownerUID;
    unsigned int mode;

    NSImageView *iconView;
    NSTextField *nameLabel;
    NSTextField *headerSizeLabel;
    NSTextField *headerDateLabel;
    NSTextField *kindValue;
    NSTextField *sizeValue;
    NSTextField *whereValue;
    NSTextField *createdValue;
    NSTextField *modifiedValue;
    NSTextField *nameField;
    NSTextField *ownerLabel;
    NSTextField *groupLabel;
    NSPopUpButton *ownerPopup;
    NSPopUpButton *groupPopup;
    NSPopUpButton *everyonePopup;
}

// path の情報パネルを出す（同じファイルのパネルが開いていれば、それを手前に出す）
+ (void)showInfoForPath:(NSString *)path;

@end
