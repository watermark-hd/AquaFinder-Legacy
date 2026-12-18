// AFFileEntry.m

#import "AFFileEntry.h"
#import <ApplicationServices/ApplicationServices.h>
#include <sys/attr.h>
#include <unistd.h>

// 読み込んだアイコンのキャッシュ（パス → [変更日, 画像]）。同じフォルダに戻ったときや、
// ウインドウが前に来て読み直したときに、もう一度作らずに済ませる。メインスレッド専用。
static NSMutableDictionary *gIconCache = nil;

// 本物のアイコンを何ポイントまでの細かさで作るか（アイコン表示のサイズが 64 を超えたら 128）
static int gRequiredIconPoints = 64;

void AFSetRequiredIconPoints(int points)
{
    gRequiredIconPoints = (points > 64) ? 128 : 64;
}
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
        AFSetImageSize(small, NSMakeSize(16, 16));
        NSImage *large = [[base copy] autorelease];
        AFSetImageSize(large, NSMakeSize(64, 64));
        icons = [NSArray arrayWithObjects:base, small, large, nil];
        [gTypeIcons setObject:icons forKey:typeKey];
    }
    return icons;
}

static BOOL AFIsThumbnailExtension(NSString *extension);

@interface AFFileEntry (Private)
- (NSArray *)typeIcons;
- (NSImage *)typeIconOfSize:(CGFloat)points;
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
    [creationDate release];
    [baseIcon release];
    [icon release];
    [largeIcon release];
    [sizedIcon release];
    [kind release];
    [super dealloc];
}

- (int)labelIndex { return label; }
- (void)setLabelIndex:(int)aLabel { label = aLabel; }
- (void)setTypeIconIsExact:(BOOL)flag { typeIconIsExact = flag; }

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
- (NSDate *)creationDate { return creationDate; }
- (void)setCreationDate:(NSDate *)date
{
    if (date != creationDate) {
        [creationDate release];
        creationDate = [date retain];
    }
}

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
                iconPoints = [[cached objectAtIndex:2] intValue];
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
        iconIsFinal = onNetworkVolume || typeIconIsExact;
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
    if (onNetworkVolume || typeIconIsExact) return NO;
    [self baseIcon];   // キャッシュにあればここで本物になる
    // 本物でも、今のアイコン表示のサイズに対して粗ければ作り直す
    return !iconIsFinal || iconPoints < gRequiredIconPoints;
}

- (void)setLoadedIcon:(NSImage *)image points:(int)points
{
    if (image == nil) return;
    [baseIcon release];
    baseIcon = [image retain];
    iconIsFinal = YES;
    iconPoints = points;
    [icon release];
    icon = nil;
    [largeIcon release];
    largeIcon = nil;
    [sizedIcon release];
    sizedIcon = nil;

    if (gIconCache == nil) gIconCache = [[NSMutableDictionary alloc] init];
    if ([gIconCache count] > kIconCacheLimit) [gIconCache removeAllObjects];
    if (modificationDate != nil) {
        [gIconCache setObject:[NSArray arrayWithObjects:modificationDate, image, [NSNumber numberWithInt:points], nil]
                       forKey:path];
    }
}

- (NSImage *)iconForSize:(CGFloat)points
{
    if (points <= 16) return [self icon];
    if (points == 64) return [self largeIcon];
    [self baseIcon];
    if (sizedIcon == nil || sizedIconSize != points) {
        [sizedIcon release];
        if (!iconIsFinal) {
            sizedIcon = [[self typeIconOfSize:points] retain];
        } else {
            sizedIcon = [baseIcon copy];
            AFSetImageSize(sizedIcon, NSMakeSize(points, points));
        }
        sizedIconSize = points;
    }
    return sizedIcon;
}

// 仮のアイコンも、大きさごとに種類で使い回す
- (NSImage *)typeIconOfSize:(CGFloat)points
{
    static NSMutableDictionary *sized = nil;
    if (sized == nil) sized = [[NSMutableDictionary alloc] init];
    NSImage *base = [[self typeIcons] objectAtIndex:0];
    NSString *key = [NSString stringWithFormat:@"%p@%d", base, (int)points];
    NSImage *image = [sized objectForKey:key];
    if (image == nil) {
        image = [[base copy] autorelease];
        AFSetImageSize(image, NSMakeSize(points, points));
        [sized setObject:image forKey:key];
    }
    return image;
}

- (NSImage *)icon
{
    [self baseIcon];
    if (icon == nil) {
        icon = [[self baseIcon] copy];
        AFSetImageSize(icon, NSMakeSize(16, 16));
    }
    return icon;
}

- (NSImage *)largeIcon
{
    [self baseIcon];
    if (largeIcon == nil) {
        largeIcon = [[self baseIcon] copy];
        AFSetImageSize(largeIcon, NSMakeSize(64, 64));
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

// 作成日が分からないもの（NAS）は変更日で比べる
- (NSComparisonResult)compareByCreationDate:(AFFileEntry *)other
{
    NSDate *mine = creationDate != nil ? creationDate : modificationDate;
    NSDate *theirs = [other creationDate] != nil ? [other creationDate] : [other modificationDate];
    NSComparisonResult result = [mine compare:theirs];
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

- (NSComparisonResult)compareByLabel:(AFFileEntry *)other
{
    // ラベルの付いたものが先、ラベルなしは最後
    int a = label, b = [other labelIndex];
    if (a != b) {
        if (a == 0) return NSOrderedDescending;
        if (b == 0) return NSOrderedAscending;
        return a < b ? NSOrderedAscending : NSOrderedDescending;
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
    else if ([key isEqualToString:@"created"]) selector = @selector(compareByCreationDate:);
    else if ([key isEqualToString:@"size"]) selector = @selector(compareBySize:);
    else if ([key isEqualToString:@"kind"]) selector = @selector(compareByKind:);
    else if ([key isEqualToString:@"label"]) selector = @selector(compareByLabel:);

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

// ---------------------------------------------------------------------------
// 画像ファイルのアイコンプレビュー（縮小版の画像をアイコンにする。Snow Leopard の Finder と同じ）

static BOOL AFIsThumbnailExtension(NSString *extension)
{
    static NSSet *extensions = nil;
    if (extensions == nil) {
        extensions = [[NSSet alloc] initWithObjects:
            @"jpg", @"jpeg", @"jpe", @"png", @"gif", @"tif", @"tiff", @"bmp", @"psd", @"jp2",
            @"crw", @"cr2", @"nef", @"orf", @"raf", @"mrw", @"dng", @"arw", @"pef", @"srf",
            @"heic", @"webp", nil];
    }
    return [extensions containsObject:[extension lowercaseString]];
}

// 正方形 pixels の中に、縦横比を保って画像を置く。大きいときは白い縁と影を付ける（写真らしく）
static NSBitmapImageRep *AFFramedThumbnail(CGImageRef image, int pixels)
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

    BOOL framed = pixels >= 32;
    CGFloat border = framed ? (pixels >= 128 ? 3 : (pixels >= 64 ? 2 : 1)) : 0;
    CGFloat margin = framed ? floor(pixels * 0.06) + border : 0;
    CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    CGFloat area = pixels - margin * 2;
    CGFloat scale = area / (w > h ? w : h);
    CGFloat dw = floor(w * scale), dh = floor(h * scale);
    CGRect imageRect = CGRectMake(floor((pixels - dw) / 2), floor((pixels - dh) / 2), dw, dh);

    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    if (framed) {
        // 白い縁（影付き）
        CGContextSaveGState(context);
        CGFloat shadowColor[4] = { 0, 0, 0, 0.45 };
        CGColorSpaceRef shadowSpace = CGColorSpaceCreateDeviceRGB();
        CGColorRef shadow = CGColorCreate(shadowSpace, shadowColor);
        CGContextSetShadowWithColor(context, CGSizeMake(0, -border), border * 1.5, shadow);
        CGColorRelease(shadow);
        CGColorSpaceRelease(shadowSpace);
        CGContextSetRGBFillColor(context, 1, 1, 1, 1);
        CGContextFillRect(context, CGRectInset(imageRect, -border, -border));
        CGContextRestoreGState(context);
    }
    CGContextDrawImage(context, imageRect, image);
    CGContextRelease(context);
    return rep;
}

static NSImage *AFThumbnailIconForPath(NSString *path, BOOL highResolution, int maxPoints)
{
    CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (source == NULL) return nil;
    int largest = (maxPoints > 64 ? 128 : 64) * (highResolution ? 2 : 1);
    // カメラの JPEG などに埋め込まれた小さなサムネイルがあればそれを使う（全体を展開しないので速い）
    NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
        (id)kCFBooleanTrue, (NSString *)kCGImageSourceCreateThumbnailFromImageIfAbsent,
        (id)kCFBooleanTrue, (NSString *)kCGImageSourceCreateThumbnailWithTransform,
        [NSNumber numberWithInt:largest], (NSString *)kCGImageSourceThumbnailMaxPixelSize,
        nil];
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
    CFRelease(source);
    if (thumbnail == NULL) return nil;

    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(64, 64)] autorelease];
    int points[3] = { 16, 64, 128 };
    int count = (maxPoints > 64) ? 3 : 2;
    int i, scale;
    for (i = 0; i < count; i++) {
        for (scale = 1; scale <= (highResolution ? 2 : 1); scale++) {
            NSBitmapImageRep *rep = AFFramedThumbnail(thumbnail, points[i] * scale);
            if (rep == nil) continue;
            [rep setSize:NSMakeSize(points[i], points[i])];
            [image addRepresentation:rep];
        }
    }
    CGImageRelease(thumbnail);
    return [[image representations] count] > 0 ? image : nil;
}

static NSImage *AFIconImageForPath(NSString *path, BOOL highResolution, int maxPoints)
{
    if (AFIsThumbnailExtension([path pathExtension])) {
        NSImage *thumbnail = AFThumbnailIconForPath(path, highResolution, maxPoints);
        if (thumbnail != nil) return thumbnail;
    }

    FSRef ref;
    if (FSPathMakeRef((const UInt8 *)[path fileSystemRepresentation], &ref, NULL) != noErr) return nil;
    IconRef iconRef = NULL;
    SInt16 label = 0;
    if (GetIconRefFromFileInfo(&ref, 0, NULL, kFSCatInfoNone, NULL, kIconServicesNormalUsageFlag,
                               &iconRef, &label) != noErr || iconRef == NULL) {
        return nil;
    }
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(64, 64)] autorelease];
    // 16pt（リスト・カラム）と 64pt（アイコン表示）。アイコン表示を大きくしていれば 128pt も。
    // Retina の Mac では、それぞれ倍の細かさの画像も入れる
    int points[3] = { 16, 64, 128 };
    int count = (maxPoints > 64) ? 3 : 2;
    int i, scale;
    for (i = 0; i < count; i++) {
        for (scale = 1; scale <= (highResolution ? 2 : 1); scale++) {
            NSBitmapImageRep *rep = AFBitmapFromIconRef(iconRef, points[i] * scale);
            if (rep == nil) continue;
            [rep setSize:NSMakeSize(points[i], points[i])];
            [image addRepresentation:rep];
        }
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
        NSImage *image = AFIconImageForPath(path, highResolution, requiredPoints);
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
        [entry setLoadedIcon:[pair objectAtIndex:1] points:requiredPoints];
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
    request->requiredPoints = gRequiredIconPoints;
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

// ---------------------------------------------------------------------------
// ラベル

// FinderInfo（32バイト）の 8〜9 バイト目が finderFlags（ファイルもフォルダも同じ位置）。
// その 1〜3 ビット目がラベルの番号。ディスク上の並びはビッグエンディアン。
struct AFFinderInfoBuffer {
    u_int32_t length;
    unsigned char finderInfo[32];
};

static BOOL AFReadFinderInfo(const char *path, unsigned char *info)
{
    struct attrlist attrs;
    memset(&attrs, 0, sizeof(attrs));
    attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
    attrs.commonattr = ATTR_CMN_FNDRINFO;
    struct AFFinderInfoBuffer buffer;
    if (getattrlist(path, &attrs, &buffer, sizeof(buffer), FSOPT_NOFOLLOW) != 0) return NO;
    memcpy(info, buffer.finderInfo, 32);
    return YES;
}

// 中身のアイコンが特別なフォルダ（ホーム・デスクトップ・書類・アプリケーションなど）が入る場所
static BOOL AFParentHasSpecialFolders(NSString *parent)
{
    static NSSet *parents = nil;
    if (parents == nil) {
        NSString *home = NSHomeDirectory();
        parents = [[NSSet alloc] initWithObjects:@"/", @"/Users", @"/Volumes", @"/Applications",
                   @"/Applications/Utilities", @"/Library", @"/System", @"/System/Library",
                   home, [home stringByAppendingPathComponent:@"Public"],
                   [home stringByAppendingPathComponent:@"Library"], nil];
    }
    return [parents containsObject:parent];
}

// 作成日と FinderInfo を1回の getattrlist で読む（返ってくる値は4バイト境界で詰まっている）
#pragma pack(push, 4)
struct AFCreationAndFinderInfoBuffer {
    u_int32_t length;
    struct timespec creationTime;
    unsigned char finderInfo[32];
};
#pragma pack(pop)

void AFReadFinderInfoForEntry(AFFileEntry *entry, BOOL isSymlink)
{
    NSString *path = [entry path];
    struct attrlist attrs;
    memset(&attrs, 0, sizeof(attrs));
    attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
    attrs.commonattr = ATTR_CMN_CRTIME | ATTR_CMN_FNDRINFO;
    struct AFCreationAndFinderInfoBuffer buffer;
    if (getattrlist([path fileSystemRepresentation], &attrs, &buffer, sizeof(buffer), FSOPT_NOFOLLOW) != 0) return;
    [entry setCreationDate:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)buffer.creationTime.tv_sec]];
    unsigned char *info = buffer.finderInfo;
    unsigned flags = ((unsigned)info[8] << 8) | info[9];
    [entry setLabelIndex:(int)((flags >> 1) & 7)];

    // 本物を読まないといけないもの: リンク（矢印の印）、カスタムアイコン、エイリアス
    if (isSymlink || (flags & 0x0400) || (flags & 0x8000)) return;
    NSString *extension = [path pathExtension];
    if ([entry isDirectory]) {
        // 拡張子のない普通のフォルダ（パッケージや特別なフォルダは除く）
        if ([extension length] > 0) return;
        if (AFParentHasSpecialFolders([path stringByDeletingLastPathComponent])) return;
    } else {
        // 拡張子があり、種類・クリエータのコードが付いていない書類（画像は縮小版を作る）
        if ([extension length] == 0 || AFIsThumbnailExtension(extension)) return;
        if (memcmp(info, "\0\0\0\0\0\0\0\0", 8) != 0) return;
    }
    [entry setTypeIconIsExact:YES];
}

int AFReadLabelAtPath(const char *path)
{
    unsigned char info[32];
    if (!AFReadFinderInfo(path, info)) return 0;
    unsigned flags = ((unsigned)info[8] << 8) | info[9];
    return (int)((flags >> 1) & 7);
}

BOOL AFWriteLabelAtPath(NSString *path, int label)
{
    const char *cpath = [path fileSystemRepresentation];
    unsigned char info[32];
    if (!AFReadFinderInfo(cpath, info)) return NO;
    unsigned flags = ((unsigned)info[8] << 8) | info[9];
    flags = (flags & ~0x0Eu) | (((unsigned)label & 7) << 1);
    info[8] = (unsigned char)(flags >> 8);
    info[9] = (unsigned char)(flags & 0xFF);
    struct attrlist attrs;
    memset(&attrs, 0, sizeof(attrs));
    attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
    attrs.commonattr = ATTR_CMN_FNDRINFO;
    return setattrlist(cpath, &attrs, info, sizeof(info), FSOPT_NOFOLLOW) == 0;
}

NSColor *AFLabelColor(int label)
{
    // Snow Leopard の Finder のラベルの色に近いもの
    switch (label) {
        case 1: return [NSColor colorWithCalibratedRed:0.66 green:0.66 blue:0.66 alpha:1.0];  // グレイ
        case 2: return [NSColor colorWithCalibratedRed:0.70 green:0.86 blue:0.36 alpha:1.0];  // グリーン
        case 3: return [NSColor colorWithCalibratedRed:0.78 green:0.60 blue:0.86 alpha:1.0];  // パープル
        case 4: return [NSColor colorWithCalibratedRed:0.47 green:0.69 blue:0.99 alpha:1.0];  // ブルー
        case 5: return [NSColor colorWithCalibratedRed:0.98 green:0.90 blue:0.36 alpha:1.0];  // イエロー
        case 6: return [NSColor colorWithCalibratedRed:0.99 green:0.45 blue:0.43 alpha:1.0];  // レッド
        case 7: return [NSColor colorWithCalibratedRed:0.99 green:0.70 blue:0.33 alpha:1.0];  // オレンジ
    }
    return nil;
}

NSString *AFLabelName(int label)
{
    switch (label) {
        case 1: return AFLocalized(@"Gray");
        case 2: return AFLocalized(@"Green");
        case 3: return AFLocalized(@"Purple");
        case 4: return AFLocalized(@"Blue");
        case 5: return AFLocalized(@"Yellow");
        case 6: return AFLocalized(@"Red");
        case 7: return AFLocalized(@"Orange");
    }
    return AFLocalized(@"No Label");
}
