// AFFileEntry.m

#import "AFFileEntry.h"
#import <ApplicationServices/ApplicationServices.h>

// 読み込んだアイコンのキャッシュ（パス → [変更日, 画像]）。同じフォルダに戻ったときや、
// ウインドウが前に来て読み直したときに、もう一度作らずに済ませる。メインスレッド専用。
static NSMutableDictionary *gIconCache = nil;
static const unsigned kIconCacheLimit = 3000;

// 種類ごとの汎用アイコン（キー → [元の画像, 16px, 64px]）。iconForFileType: と
// その縮小コピーは Tiger の iBook で1回 13ms ほどかかるので、種類ごとに1回だけ作って使い回す。
static NSMutableDictionary *gTypeIcons = nil;

static NSArray *AFTypeIcons(NSString *typeKey, NSString *fileType)
{
    if (gTypeIcons == nil) gTypeIcons = [[NSMutableDictionary alloc] init];
    NSArray *icons = [gTypeIcons objectForKey:typeKey];
    if (icons == nil) {
        NSImage *base = [[NSWorkspace sharedWorkspace] iconForFileType:fileType];
        NSImage *small = [[base copy] autorelease];
        [small setSize:NSMakeSize(16, 16)];
        NSImage *large = [[base copy] autorelease];
        [large setSize:NSMakeSize(64, 64)];
        icons = [NSArray arrayWithObjects:base, small, large, nil];
        [gTypeIcons setObject:icons forKey:typeKey];
    }
    return icons;
}

@interface AFFileEntry (Private)
- (NSArray *)typeIcons;
@end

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
        // ローカルで、前に読んだことがあればキャッシュの本物を使う
        if (!onNetworkVolume) {
            NSArray *cached = [gIconCache objectForKey:path];
            if (cached != nil && [[cached objectAtIndex:0] isEqual:modificationDate]) {
                baseIcon = [[cached objectAtIndex:1] retain];
                iconIsFinal = YES;
                return baseIcon;
            }
        }
        // 種類から決まる汎用アイコン（ファイルには触らないのですぐ出せる）。
        // NAS ではこれをそのまま使い、ローカルでは本物が届くまでの仮のアイコンにする
        NSArray *icons = [self typeIcons];
        baseIcon = [[icons objectAtIndex:0] retain];
        icon = [[icons objectAtIndex:1] retain];
        largeIcon = [[icons objectAtIndex:2] retain];
        iconIsFinal = onNetworkVolume;
    }
    return baseIcon;
}

- (NSArray *)typeIcons
{
    if ([self isFolder]) {
        return AFTypeIcons(@"/fldr", NSFileTypeForHFSTypeCode('fldr'));
    }
    NSString *extension = [[path pathExtension] lowercaseString];
    if ([extension isEqualToString:@"app"]) {
        // 拡張子 "app" からは汎用アイコンが取れないので、アプリケーションの種類コードで
        return AFTypeIcons(@"/APPL", NSFileTypeForHFSTypeCode('APPL'));
    }
    return AFTypeIcons(extension, extension);
}

- (BOOL)needsIconLoad
{
    if (onNetworkVolume) return NO;
    [self baseIcon];   // キャッシュにあればここで本物になる
    return !iconIsFinal;
}

- (void)setLoadedIcon:(NSImage *)image
{
    if (image == nil) return;
    [baseIcon release];
    baseIcon = [image retain];
    iconIsFinal = YES;
    [icon release];
    icon = nil;
    [largeIcon release];
    largeIcon = nil;

    if (gIconCache == nil) gIconCache = [[NSMutableDictionary alloc] init];
    if ([gIconCache count] > kIconCacheLimit) [gIconCache removeAllObjects];
    if (modificationDate != nil) {
        [gIconCache setObject:[NSArray arrayWithObjects:modificationDate, image, nil] forKey:path];
    }
}

- (NSImage *)icon
{
    [self baseIcon];
    if (icon == nil) {
        icon = [[self baseIcon] copy];
        [icon setSize:NSMakeSize(16, 16)];
    }
    return icon;
}

- (NSImage *)largeIcon
{
    [self baseIcon];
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

// ---------------------------------------------------------------------------
// アイコンを裏のスレッドで作る

// IconRef を size ピクセル四方のビットマップに描く（CoreGraphics だけなのでスレッドから呼べる）
static NSBitmapImageRep *AFBitmapFromIconRef(IconRef iconRef, int pixels)
{
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:pixels pixelsHigh:pixels bitsPerSample:8
                 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:pixels * 4 bitsPerPixel:32] autorelease];
    if (rep == nil) return nil;
    memset([rep bitmapData], 0, pixels * pixels * 4);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate([rep bitmapData], pixels, pixels, 8, pixels * 4,
                                                 colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (context == NULL) return nil;
    CGRect rect = CGRectMake(0, 0, pixels, pixels);
    PlotIconRefInContext(context, &rect, kAlignNone, kTransformNone, NULL, kPlotIconRefNormalFlags, iconRef);
    CGContextRelease(context);
    return rep;
}

static NSImage *AFIconImageForPath(NSString *path, BOOL highResolution)
{
    FSRef ref;
    if (FSPathMakeRef((const UInt8 *)[path fileSystemRepresentation], &ref, NULL) != noErr) return nil;
    IconRef iconRef = NULL;
    SInt16 label = 0;
    if (GetIconRefFromFileInfo(&ref, 0, NULL, kFSCatInfoNone, NULL, kIconServicesNormalUsageFlag,
                               &iconRef, &label) != noErr || iconRef == NULL) {
        return nil;
    }
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(64, 64)] autorelease];
    // 16px（リスト・カラム）と 64px（アイコン表示）。Retina の Mac では倍の大きさも
    int sizes[4] = { 16, 64, 32, 128 };
    int count = highResolution ? 4 : 2;
    int i;
    for (i = 0; i < count; i++) {
        NSBitmapImageRep *rep = AFBitmapFromIconRef(iconRef, sizes[i]);
        if (rep == nil) continue;
        // 32px・128px は 16pt・64pt の2倍の細かさとして入れる
        int points = (sizes[i] == 32) ? 16 : (sizes[i] == 128) ? 64 : sizes[i];
        [rep setSize:NSMakeSize(points, points)];
        [image addRepresentation:rep];
    }
    ReleaseIconRef(iconRef);
    return [[image representations] count] > 0 ? image : nil;
}

@implementation AFIconLoadRequest

- (void)dealloc
{
    [paths release];
    [entryByPath release];
    [target release];
    [super dealloc];
}

- (void)cancel
{
    cancelled = YES;
    finished = YES;
    [target release];
    target = nil;
}

- (BOOL)isFinished
{
    return finished;
}

// 最後の applyBatch: のあとに呼ばれる（メインスレッドの順番どおり）。
// target を持ち続けると、target がこの依頼を持っているときに循環参照になるので手放す
- (void)finish:(id)unused
{
    finished = YES;
    [target release];
    target = nil;
}

- (void)run:(id)unused
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    // iBook G4 は CPU が1つなので、画面の描画（メインスレッド）を先にさせる
    [NSThread setThreadPriority:0.1];
    NSMutableArray *batch = [NSMutableArray array];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while (!cancelled && (path = [e nextObject]) != nil) {
        NSAutoreleasePool *inner = [[NSAutoreleasePool alloc] init];
        NSImage *image = AFIconImageForPath(path, highResolution);
        if (image != nil) [batch addObject:[NSArray arrayWithObjects:path, image, nil]];
        // 少しずつ画面に出す（最初の数件はすぐに）
        if ([batch count] >= 8) {
            [self performSelectorOnMainThread:@selector(applyBatch:) withObject:[[batch copy] autorelease]
                                waitUntilDone:NO];
            [batch removeAllObjects];
        }
        [inner release];
    }
    if (!cancelled && [batch count] > 0) {
        [self performSelectorOnMainThread:@selector(applyBatch:) withObject:batch waitUntilDone:NO];
    }
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [self release];   // AFLoadIconsInBackground でスレッド用に retain した分
    [pool release];
}

- (void)applyBatch:(NSArray *)batch
{
    if (cancelled) return;
    NSEnumerator *e = [batch objectEnumerator];
    NSArray *pair;
    while ((pair = [e nextObject]) != nil) {
        AFFileEntry *entry = [entryByPath objectForKey:[pair objectAtIndex:0]];
        [entry setLoadedIcon:[pair objectAtIndex:1]];
    }
    [target performSelector:selector withObject:self];
}

@end

AFIconLoadRequest *AFLoadIconsInBackground(NSArray *entries, id target, SEL selector)
{
    AFIconLoadRequest *request = [[[AFIconLoadRequest alloc] init] autorelease];
    NSMutableArray *paths = [NSMutableArray array];
    NSMutableDictionary *byPath = [NSMutableDictionary dictionary];
    NSEnumerator *e = [entries objectEnumerator];
    AFFileEntry *entry;
    while ((entry = [e nextObject]) != nil) {
        if ([entry needsIconLoad]) {
            [paths addObject:[entry path]];
            [byPath setObject:entry forKey:[entry path]];
        }
    }
    request->paths = [paths copy];
    request->entryByPath = [byPath retain];
    request->target = [target retain];
    request->selector = selector;
    // Retina の Mac か（10.7 以降のメソッドがあり、倍率が 2 以上）。NSScreen はメインスレッドで
    NSScreen *screen = [NSScreen mainScreen];
    if ([screen respondsToSelector:@selector(backingScaleFactor)]) {
        request->highResolution = [screen backingScaleFactor] > 1.5;
    }
    if ([paths count] > 0) {
        [request retain];   // スレッドが終わるまで
        [NSThread detachNewThreadSelector:@selector(run:) toTarget:request withObject:nil];
    } else {
        [request finish:nil];
    }
    return request;
}
