// AFCompat.h
// 10.4 SDK（Tiger）と現行SDKの差を吸収するための定義。
//
// このプロジェクトのソースは Apple gcc 4.0（Tiger）でもコンパイルできるよう、
// Objective-C 1.0 の書き方だけで書く:
//   - @property / ドット記法 / for-in / ブロック / GCD / リテラル(@[] @{}) は使わない
//   - メモリ管理は手動（retain / release / autorelease）
//   - 裏の処理は NSThread、結果は performSelectorOnMainThread で受け取る

#import <Cocoa/Cocoa.h>

// NSInteger / NSUInteger / CGFloat は 10.5 で追加された型。
// 現行SDKのデリゲートメソッドは NSInteger（64bitでは long）で宣言されているので、
// 型を合わせないと Apple Silicon で戻り値が壊れる。10.4 では int / float にする。
#ifndef NSINTEGER_DEFINED
typedef int NSInteger;
typedef unsigned int NSUInteger;
#define NSINTEGER_DEFINED 1
#endif

#ifndef CGFLOAT_DEFINED
typedef float CGFloat;
#define CGFLOAT_DEFINED 1
#endif

// 10.6 以降にしかないメソッドを、存在チェックしたうえで呼ぶための宣言
#if !defined(MAC_OS_X_VERSION_10_6) || MAC_OS_X_VERSION_MAX_ALLOWED < MAC_OS_X_VERSION_10_6
@interface NSImage (AFSnowLeopardDrawing)
- (void)drawInRect:(NSRect)dstRect fromRect:(NSRect)srcRect operation:(NSCompositingOperation)op
          fraction:(CGFloat)delta respectFlipped:(BOOL)respectContextIsFlipped hints:(NSDictionary *)hints;
@end
#endif

// 10.7 以降（Retina の倍率）
#if !defined(MAC_OS_X_VERSION_10_7) || MAC_OS_X_VERSION_MAX_ALLOWED < 1070
@interface NSScreen (AFLionResolution)
- (CGFloat)backingScaleFactor;
@end
#endif

// 10.5 以降（メニューの項目にビューを入れる）
#if !defined(MAC_OS_X_VERSION_10_5) || MAC_OS_X_VERSION_MAX_ALLOWED < 1050
@interface NSMenuItem (AFLeopardMenuView)
- (void)setView:(NSView *)view;
@end
@interface NSView (AFLeopardMenuView)
- (NSMenuItem *)enclosingMenuItem;
@end
@interface NSMenu (AFLeopardMenuView)
- (void)cancelTracking;
@end
#endif

// 10.6 以降（項目の位置を決めてメニューを出す）
#if !defined(MAC_OS_X_VERSION_10_6) || MAC_OS_X_VERSION_MAX_ALLOWED < 1060
@interface NSMenu (AFSnowLeopardPopUp)
- (BOOL)popUpMenuPositioningItem:(NSMenuItem *)item atLocation:(NSPoint)location inView:(NSView *)view;
@end
#endif

// 10.10 以降（タイトルバーを透明にする）
#if !defined(MAC_OS_X_VERSION_10_10) || MAC_OS_X_VERSION_MAX_ALLOWED < 101000
@interface NSWindow (AFYosemiteTitlebar)
- (void)setTitlebarAppearsTransparent:(BOOL)flag;
@end
#endif

// NSImage の大きさを変える。10.4 / 10.5 では setScalesWhenResized: を YES にしないと、
// 中の画像が縮まずに、はみ出した部分が切り落とされる（10.6 以降は常に縮むので不要で、非推奨）
static inline void AFSetImageSize(NSImage *image, NSSize size)
{
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#endif
    if ([image respondsToSelector:@selector(setScalesWhenResized:)]) {
        [image setScalesWhenResized:YES];
    }
#if defined(__clang__)
#pragma clang diagnostic pop
#endif
    [image setSize:size];
}

// 日本語のローカライズ文字列（Resources/ja.lproj/Localizable.strings）
#define AFLocalized(key) NSLocalizedString((key), nil)
