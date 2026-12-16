// AFFileEntry.m

#import "AFFileEntry.h"
#import <ApplicationServices/ApplicationServices.h>

@implementation AFFileEntry

- (id)initWithPath:(NSString *)aPath name:(NSString *)aName isDirectory:(BOOL)dir
              size:(unsigned long long)aSize modificationDate:(NSDate *)date
   onNetworkVolume:(BOOL)network
{
    self = [super init];
    if (self) {
        path = [aPath copy];
        name = [aName copy];
        isDirectory = dir;
        size = aSize;
        modificationDate = [date retain];
        onNetworkVolume = network;
    }
    return self;
}

- (void)dealloc
{
    [path release];
    [name release];
    [modificationDate release];
    [icon release];
    [kind release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (NSString *)name { return name; }
- (BOOL)isDirectory { return isDirectory; }
- (unsigned long long)size { return size; }
- (NSDate *)modificationDate { return modificationDate; }

- (NSImage *)icon
{
    if (icon == nil) {
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSImage *image;
        if (onNetworkVolume) {
            // NAS のファイルは1件ごとに本物のアイコンを読むと遅いので、
            // 拡張子から決まる汎用アイコンで代用する
            if (isDirectory && [[path pathExtension] length] == 0) {
                image = [ws iconForFileType:NSFileTypeForHFSTypeCode('fldr')];
            } else {
                image = [ws iconForFileType:[path pathExtension]];
            }
        } else {
            image = [ws iconForFile:path];
        }
        icon = [image copy];
        [icon setSize:NSMakeSize(16, 16)];
    }
    return icon;
}

- (NSString *)kind
{
    if (kind == nil) {
        CFStringRef kindRef = NULL;
        OSStatus status;
        if (isDirectory && [[path pathExtension] length] == 0) {
            status = -1; // 普通のフォルダは問い合わせるまでもない
        } else if (onNetworkVolume) {
            // NAS のファイルは拡張子だけから種類を決める（ファイル自体には触らない）
            status = LSCopyKindStringForTypeInfo(kLSUnknownType, kLSUnknownCreator,
                                                 (CFStringRef)[path pathExtension], &kindRef);
        } else {
            status = LSCopyKindStringForURL((CFURLRef)[NSURL fileURLWithPath:path], &kindRef);
        }
        if (status == noErr && kindRef != NULL) {
            kind = [(NSString *)kindRef copy];
            CFRelease(kindRef);
        } else if (isDirectory) {
            kind = [AFLocalized(@"Folder") copy];
        } else {
            kind = [AFLocalized(@"Document") copy];
        }
    }
    return kind;
}

- (NSComparisonResult)compareByName:(AFFileEntry *)other
{
    return [name compare:[other name] options:(NSCaseInsensitiveSearch | NSNumericSearch)];
}

@end
