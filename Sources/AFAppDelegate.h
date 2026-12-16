// AFAppDelegate.h
// アプリ全体: メニューバーの組み立てと、開いているウインドウの管理

#import "AFCompat.h"

@interface AFAppDelegate : NSObject
{
    NSMutableArray *windowControllers;
}

- (void)openBrowserWindowAtPath:(NSString *)path;
- (IBAction)newWindow:(id)sender;

@end
