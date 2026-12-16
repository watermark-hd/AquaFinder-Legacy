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
    [baseIcon release];
    [icon release];
    [largeIcon release];
    [kind release];
    [super dealloc];
}

- (NSString *)path { return path; }
- (NSString *)name { return name; }

- (void)setName:(NSString *)aName
{
    if (aName != name) {
        [name release];
        name = [aName copy];
    }
}
- (BOOL)isDirectory { return isDirectory; }
- (unsigned long long)size { return size; }
- (NSDate *)modificationDate { return modificationDate; }

// フォルダの形をした「パッケージ」（.app など、Finder では1つのファイルに見えるもの）の
// 代表的な拡張子。NAS 上ではファイルに触らずに判定したいので、拡張子だけで決める。
static BOOL AFExtensionIsPackage(NSString *extension)
{
    static NSSet *packages = nil;
    if (packages == nil) {
        packages = [[NSSet alloc] initWithObjects:
            @"app", @"bundle", @"framework", @"plugin", @"kext", @"pkg", @"mpkg",
            @"rtfd", @"prefpane", @"qlgenerator", @"mdimporter", @"saver", @"wdgt",
            @"xcodeproj", @"pbproj", @"key", @"pages", @"numbers", @"band",
            @"photoslibrary", @"fcpbundle", @"sparsebundle", nil];
    }
    return [packages containsObject:[extension lowercaseString]];
}

- (BOOL)isFolder
{
    if (!isDirectory) return NO;
    NSString *extension = [path pathExtension];
    if ([extension length] == 0) return YES;
    // 名前に「.」が入っているだけの普通のフォルダ（例: "10.4.11"）も多いので、
    // パッケージとして知られた拡張子でなければフォルダとして扱う
    if (AFExtensionIsPackage(extension)) return NO;
    if (onNetworkVolume) return YES;
    if (!packageChecked) {
        // ローカルなら本当にパッケージかを1回だけ確かめる（拡張子の一覧に無い種類のため）
        isPackage = [[NSWorkspace sharedWorkspace] isFilePackageAtPath:path];
        packageChecked = YES;
    }
    return !isPackage;
}

- (NSImage *)baseIcon
{
    if (baseIcon == nil) {
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSImage *image;
        if (onNetworkVolume) {
            // NAS のファイルは1件ごとに本物のアイコンを読むと遅いので、
            // 拡張子から決まる汎用アイコンで代用する
            if ([self isFolder]) {
                image = [ws iconForFileType:NSFileTypeForHFSTypeCode('fldr')];
            } else if ([[[path pathExtension] lowercaseString] isEqualToString:@"app"]) {
                // 拡張子 "app" からは汎用アイコンが取れないので、アプリケーションの種類コードで
                image = [ws iconForFileType:NSFileTypeForHFSTypeCode('APPL')];
            } else {
                image = [ws iconForFileType:[path pathExtension]];
            }
        } else {
            image = [ws iconForFile:path];
        }
        baseIcon = [image retain];
    }
    return baseIcon;
}

- (NSImage *)icon
{
    if (icon == nil) {
        icon = [[self baseIcon] copy];
        [icon setSize:NSMakeSize(16, 16)];
    }
    return icon;
}

- (NSImage *)largeIcon
{
    if (largeIcon == nil) {
        largeIcon = [[self baseIcon] copy];
        [largeIcon setSize:NSMakeSize(64, 64)];
    }
    return largeIcon;
}

- (NSString *)kind
{
    if (kind == nil) {
        CFStringRef kindRef = NULL;
        OSStatus status;
        if ([self isFolder]) {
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
        } else if ([self isFolder]) {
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

- (NSComparisonResult)compareByDate:(AFFileEntry *)other
{
    NSComparisonResult result = [modificationDate compare:[other modificationDate]];
    return result != NSOrderedSame ? result : [self compareByName:other];
}

- (NSComparisonResult)compareBySize:(AFFileEntry *)other
{
    BOOL selfFolder = [self isFolder], otherFolder = [other isFolder];
    if (selfFolder != otherFolder) {
        return selfFolder ? NSOrderedAscending : NSOrderedDescending;
    }
    if (!selfFolder && size != [other size]) {
        return size < [other size] ? NSOrderedAscending : NSOrderedDescending;
    }
    return [self compareByName:other];
}

- (NSComparisonResult)compareByKind:(AFFileEntry *)other
{
    NSComparisonResult result = [[self kind] compare:[other kind] options:NSCaseInsensitiveSearch];
    return result != NSOrderedSame ? result : [self compareByName:other];
}

@end

NSArray *AFEntriesWithLocalizedNames(NSArray *entries, NSString *parentPath)
{
    // 日本語の表示名を持つフォルダがあるのは、この2か所だけ
    if (![parentPath isEqualToString:NSHomeDirectory()] && ![parentPath isEqualToString:@"/"]) {
        return entries;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSEnumerator *e = [entries objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        NSString *display = [fm displayNameAtPath:[entry path]];
        if (display != nil && ![display isEqualToString:[entry name]]) {
            [entry setName:display];
        }
    }
    return [entries sortedArrayUsingSelector:@selector(compareByName:)];
}

NSArray *AFSortEntries(NSArray *entries, NSString *key, BOOL ascending)
{
    SEL selector = @selector(compareByName:);
    if ([key isEqualToString:@"date"]) selector = @selector(compareByDate:);
    else if ([key isEqualToString:@"size"]) selector = @selector(compareBySize:);
    else if ([key isEqualToString:@"kind"]) selector = @selector(compareByKind:);

    NSArray *sorted = [entries sortedArrayUsingSelector:selector];
    if (ascending) {
        return sorted;
    }
    return [[sorted reverseObjectEnumerator] allObjects];
}
