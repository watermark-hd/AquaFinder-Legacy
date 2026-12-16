// main.m
// nib を使わずにコードだけでアプリを組み立てる（古いOSと現行OSの両方で
// 同じように動かすため。現行のXcodeで作ったnibは Tiger では読めない）。

#import "AFCompat.h"
#import "AFAppDelegate.h"

int main(int argc, char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    [NSApplication sharedApplication];
    AFAppDelegate *delegate = [[AFAppDelegate alloc] init];
    [NSApp setDelegate:(id)delegate];
    [NSApp run];

    [delegate release];
    [pool release];
    return 0;
}
