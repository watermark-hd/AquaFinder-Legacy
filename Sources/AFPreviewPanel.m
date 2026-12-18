// AFPreviewPanel.m

#import "AFPreviewPanel.h"
#import "AFFileEntry.h"
#import "AFFormatters.h"
#import <ApplicationServices/ApplicationServices.h>

static const unsigned kImageCacheLimit = 7;     // 今の画像と前後をいくつか
static const int kPrefetchCount = 2;            // 前後それぞれ何枚先まで読んでおくか

// ImageIO で読める画像の拡張子（Tiger 10.4 の ImageIO が読めるもの。RAW も含む）
static BOOL AFIsImageExtension(NSString *extension)
{
    static NSSet *extensions = nil;
    if (extensions == nil) {
        extensions = [[NSSet alloc] initWithObjects:
            @"jpg", @"jpeg", @"jpe", @"png", @"gif", @"tif", @"tiff", @"bmp", @"psd",
            @"jp2", @"tga", @"pict", @"pct", @"ico", @"icns", @"sgi", @"exr",
            @"crw", @"cr2", @"nef", @"orf", @"raf", @"mrw", @"dng", @"arw", @"pef", @"srf",
            @"heic", @"webp", nil];
    }
    return [extensions containsObject:[extension lowercaseString]];
}

static BOOL AFIsTextExtension(NSString *extension)
{
    static NSSet *extensions = nil;
    if (extensions == nil) {
        extensions = [[NSSet alloc] initWithObjects:
            @"txt", @"text", @"md", @"markdown", @"log", @"csv", @"tsv", @"ini", @"conf", @"cfg",
            @"c", @"h", @"m", @"mm", @"cpp", @"cc", @"hpp", @"swift", @"py", @"rb", @"pl", @"sh",
            @"js", @"json", @"css", @"html", @"htm", @"xml", @"plist", @"strings", @"yml", @"yaml",
            @"makefile", nil];
    }
    return [extensions containsObject:[extension lowercaseString]];
}

// ---------------------------------------------------------------------------
// 裏のスレッドで画像を縮小して読む（ImageIO と CoreGraphics だけを使う）

static NSImage *AFLoadScaledImage(NSString *path, int maxPixels)
{
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)url, NULL);
    if (source == NULL) return nil;

    // 元の大きさ（縮小しすぎ・拡大しすぎを避ける。ステータスにも出す）
    int width = 0, height = 0, orientation = 1;
    CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
    if (properties != NULL) {
        NSNumber *w = [(NSDictionary *)properties objectForKey:(NSString *)kCGImagePropertyPixelWidth];
        NSNumber *h = [(NSDictionary *)properties objectForKey:(NSString *)kCGImagePropertyPixelHeight];
        NSNumber *o = [(NSDictionary *)properties objectForKey:(NSString *)kCGImagePropertyOrientation];
        width = [w intValue];
        height = [h intValue];
        if (o != nil) orientation = [o intValue];
        CFRelease(properties);
    }
    // 縦向き写真（EXIF の向き 5〜8）は幅と高さが入れ替わる
    if (orientation >= 5 && orientation <= 8) {
        int t = width; width = height; height = t;
    }

    NSDictionary *options = [NSDictionary dictionaryWithObjectsAndKeys:
        (id)kCFBooleanTrue, (NSString *)kCGImageSourceCreateThumbnailFromImageAlways,
        (id)kCFBooleanTrue, (NSString *)kCGImageSourceCreateThumbnailWithTransform,
        [NSNumber numberWithInt:maxPixels], (NSString *)kCGImageSourceThumbnailMaxPixelSize,
        nil];
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
    CFRelease(source);
    if (image == NULL) return nil;

    // CGImage → NSBitmapImageRep（NSBitmapImageRep の initWithCGImage: は 10.5 からなので描き写す）
    size_t pw = CGImageGetWidth(image), ph = CGImageGetHeight(image);
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:pw pixelsHigh:ph bitsPerSample:8 samplesPerPixel:4
                        hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:pw * 4 bitsPerPixel:32] autorelease];
    if (rep == nil) {
        CGImageRelease(image);
        return nil;
    }
    memset([rep bitmapData], 0, pw * ph * 4);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate([rep bitmapData], pw, ph, 8, pw * 4, colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (context == NULL) {
        CGImageRelease(image);
        return nil;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, pw, ph), image);
    CGContextRelease(context);
    CGImageRelease(image);

    if (width <= 0 || height <= 0) {
        width = (int)pw;
        height = (int)ph;
    }
    // 画像の「大きさ」は元のピクセル数にしておく（表示側が拡大しすぎないように）
    NSSize size = NSMakeSize(width, height);
    [rep setSize:size];
    NSImage *result = [[[NSImage alloc] initWithSize:size] autorelease];
    [result addRepresentation:rep];
    return result;
}

// ---------------------------------------------------------------------------
// プレビューを描くビュー（画像は縦横比を保って中央に。画像でなければ大きなアイコン）

@interface AFPreviewView : NSView
{
    NSImage *image;
    NSImage *icon;
    NSString *caption;
    NSString *detail;
}
- (void)setImage:(NSImage *)anImage;
- (void)setIcon:(NSImage *)anIcon caption:(NSString *)aCaption detail:(NSString *)aDetail;
@end

@implementation AFPreviewView

- (void)dealloc
{
    [image release];
    [icon release];
    [caption release];
    [detail release];
    [super dealloc];
}

- (BOOL)isOpaque { return YES; }

- (void)setImage:(NSImage *)anImage
{
    [image release];
    image = [anImage retain];
    [icon release];
    icon = nil;
    [self setNeedsDisplay:YES];
}

- (void)setIcon:(NSImage *)anIcon caption:(NSString *)aCaption detail:(NSString *)aDetail
{
    [image release];
    image = nil;
    [icon release];
    icon = [anIcon copy];
    AFSetImageSize(icon, NSMakeSize(128, 128));
    [caption release];
    caption = [aCaption copy];
    [detail release];
    detail = [aDetail copy];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect
{
    [[NSColor colorWithCalibratedWhite:0.12 alpha:1.0] set];
    NSRectFill(dirtyRect);
    NSRect bounds = NSInsetRect([self bounds], 10, 10);

    if (image != nil) {
        NSSize size = [image size];
        if (size.width <= 0 || size.height <= 0) return;
        // 縦横比を保って収める。小さい画像は拡大しない
        CGFloat scale = bounds.size.width / size.width;
        if (bounds.size.height / size.height < scale) scale = bounds.size.height / size.height;
        if (scale > 1.0) scale = 1.0;
        NSSize drawn = NSMakeSize(floor(size.width * scale), floor(size.height * scale));
        NSRect rect = NSMakeRect(floor(NSMidX(bounds) - drawn.width / 2), floor(NSMidY(bounds) - drawn.height / 2),
                                 drawn.width, drawn.height);
        [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
        [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
        return;
    }

    if (icon != nil) {
        NSRect iconRect = NSMakeRect(floor(NSMidX(bounds) - 64), floor(NSMidY(bounds) - 24), 128, 128);
        [icon drawInRect:iconRect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];

        NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [paragraph setAlignment:NSCenterTextAlignment];
        [paragraph setLineBreakMode:NSLineBreakByTruncatingMiddle];
        NSDictionary *nameAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont boldSystemFontOfSize:14.0], NSFontAttributeName,
            [NSColor whiteColor], NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
        NSDictionary *detailAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSFont systemFontOfSize:12.0], NSFontAttributeName,
            [NSColor colorWithCalibratedWhite:0.75 alpha:1.0], NSForegroundColorAttributeName,
            paragraph, NSParagraphStyleAttributeName, nil];
        NSRect nameRect = NSMakeRect(bounds.origin.x, NSMinY(iconRect) - 30, bounds.size.width, 20);
        if (caption != nil) [caption drawInRect:nameRect withAttributes:nameAttrs];
        NSRect detailRect = NSMakeRect(bounds.origin.x, NSMinY(nameRect) - 20, bounds.size.width, 18);
        if (detail != nil) [detail drawInRect:detailRect withAttributes:detailAttrs];
    }
}

@end

// ---------------------------------------------------------------------------
// キー入力を受け取らないパネル（矢印キーやスペースは、後ろのウインドウの一覧に届く）

@interface AFPreviewNSPanel : NSPanel
@end

@implementation AFPreviewNSPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

// ---------------------------------------------------------------------------

@interface AFPreviewController (Private)
- (void)buildPanel;
- (void)showCurrent;
- (void)requestImagesForPaths:(NSArray *)paths;
- (void)imageLoaded:(NSArray *)result;
- (void)worker:(id)unused;
@end

@implementation AFPreviewController

+ (AFPreviewController *)sharedController
{
    static AFPreviewController *shared = nil;
    if (shared == nil) shared = [[AFPreviewController alloc] init];
    return shared;
}

- (id)init
{
    self = [super init];
    if (self) {
        imageCache = [[NSMutableDictionary alloc] init];
        cacheOrder = [[NSMutableArray alloc] init];
        requestedPaths = [[NSMutableSet alloc] init];
        queue = [[NSMutableArray alloc] init];
        queueLock = [[NSConditionLock alloc] initWithCondition:0];
        // 画面いっぱいに出しても粗くならない大きさまで縮小して読む
        NSRect screen = [[NSScreen mainScreen] frame];
        maxPixelSize = (int)(screen.size.width > screen.size.height ? screen.size.width : screen.size.height);
        if ([[NSScreen mainScreen] respondsToSelector:@selector(backingScaleFactor)]) {
            maxPixelSize = (int)(maxPixelSize * [[NSScreen mainScreen] backingScaleFactor]);
        }
        if (maxPixelSize < 800) maxPixelSize = 800;
        // 読み込み係のスレッドは1本だけ（iBook の CPU は1つなので、並べても速くならない）
        [NSThread detachNewThreadSelector:@selector(worker:) toTarget:self withObject:nil];
    }
    return self;
}

- (void)buildPanel
{
    if (panel != nil) return;
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    NSSize size = NSMakeSize(floor(screen.size.width * 0.6), floor(screen.size.height * 0.65));
    NSRect frame = NSMakeRect(floor(NSMidX(screen) - size.width / 2), floor(NSMidY(screen) - size.height / 2),
                              size.width, size.height);
    panel = [[AFPreviewNSPanel alloc] initWithContentRect:frame
                                                styleMask:(NSTitledWindowMask | NSClosableWindowMask
                                                           | NSResizableWindowMask | NSUtilityWindowMask)
                                                  backing:NSBackingStoreBuffered defer:YES];
    [panel setFloatingPanel:YES];
    [panel setBecomesKeyOnlyIfNeeded:YES];
    [panel setHidesOnDeactivate:YES];
    [panel setMinSize:NSMakeSize(240, 180)];
    [panel setFrameAutosaveName:@"AFPreviewPanel"];

    NSView *content = [panel contentView];
    previewView = [[AFPreviewView alloc] initWithFrame:[content bounds]];
    [previewView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [content addSubview:previewView];

    textScrollView = [[NSScrollView alloc] initWithFrame:[content bounds]];
    [textScrollView setHasVerticalScroller:YES];
    [textScrollView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    NSSize textSize = [textScrollView contentSize];
    textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, textSize.width, textSize.height)];
    [textView setEditable:NO];
    [textView setSelectable:NO];   // パネルはキー入力を受け取らないので選択もさせない
    [textView setRichText:NO];
    [textView setFont:[NSFont userFixedPitchFontOfSize:11.0]];
    [textView setAutoresizingMask:NSViewWidthSizable];
    [textView setTextContainerInset:NSMakeSize(6, 6)];
    [textScrollView setDocumentView:textView];
}

- (BOOL)isVisible
{
    return panel != nil && [panel isVisible];
}

- (id)owner
{
    return owner;
}

- (void)close
{
    [panel orderOut:nil];
    owner = nil;
    [currentEntry release];
    currentEntry = nil;
    [currentPath release];
    currentPath = nil;
    // 読み込み待ちも取り消す（閉じたあとに裏で読み続けない）
    [queueLock lock];
    [queue removeAllObjects];
    [queueLock unlockWithCondition:0];
    [requestedPaths removeAllObjects];
}

- (void)showEntry:(AFFileEntry *)entry neighbors:(NSArray *)neighbors owner:(id)anOwner
{
    if (entry == nil) return;
    [self buildPanel];
    owner = anOwner;
    [currentEntry release];
    currentEntry = [entry retain];
    [currentPath release];
    currentPath = [[entry path] copy];

    // 読む順: 今の画像 → 次 → 前 → その次 → その前（矢印キーで行きそうな順）
    NSMutableArray *wanted = [NSMutableArray array];
    if (AFIsImageExtension([currentPath pathExtension])) [wanted addObject:currentPath];
    NSUInteger index = [neighbors indexOfObjectIdenticalTo:entry];
    if (index != NSNotFound) {
        int step;
        for (step = 1; step <= kPrefetchCount; step++) {
            int sign;
            for (sign = 1; sign >= -1; sign -= 2) {
                int i = (int)index + step * sign;
                if (i < 0 || i >= (int)[neighbors count]) continue;
                AFFileEntry *neighbor = [neighbors objectAtIndex:i];
                if (![neighbor isDirectory] && AFIsImageExtension([[neighbor path] pathExtension])) {
                    [wanted addObject:[neighbor path]];
                }
            }
        }
    }
    [self requestImagesForPaths:wanted];
    [self showCurrent];
    if (![panel isVisible]) [panel orderFront:nil];
}

- (void)showCurrent
{
    NSString *name = [currentEntry name];
    [panel setTitle:(name != nil ? name : @"")];
    NSString *extension = [[currentPath pathExtension] lowercaseString];
    NSView *content = [panel contentView];

    // テキスト: 中身を出す（大きなファイルでも先頭の 256KB だけ）
    if (![currentEntry isDirectory] && AFIsTextExtension(extension)) {
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:currentPath];
        NSData *data = [handle readDataOfLength:256 * 1024];
        [handle closeFile];
        NSString *text = nil;
        if (data != nil) {
            text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
            if (text == nil) text = [[[NSString alloc] initWithData:data encoding:NSShiftJISStringEncoding] autorelease];
            if (text == nil) text = [[[NSString alloc] initWithData:data encoding:NSMacOSRomanStringEncoding] autorelease];
        }
        if (text != nil) {
            [textView setString:text];
            [textView scrollRangeToVisible:NSMakeRange(0, 0)];
            if ([textScrollView superview] == nil) {
                [previewView removeFromSuperview];
                [textScrollView setFrame:[content bounds]];
                [content addSubview:textScrollView];
            }
            return;
        }
    }

    if ([previewView superview] == nil) {
        [textScrollView removeFromSuperview];
        [previewView setFrame:[content bounds]];
        [content addSubview:previewView];
    }

    // 画像: 読み終わっていればすぐ出す。まだならアイコンを出しておき、届いたら差し替える
    NSImage *cached = [imageCache objectForKey:currentPath];
    if (cached != nil) {
        [previewView setImage:cached];
        return;
    }

    // PDF: 1ページ目（NSImage がその場で描く）
    if ([extension isEqualToString:@"pdf"]) {
        NSImage *pdf = [[[NSImage alloc] initWithContentsOfFile:currentPath] autorelease];
        if (pdf != nil) {
            [previewView setImage:pdf];
            return;
        }
    }

    NSString *detail;
    if ([currentEntry isDirectory]) {
        detail = [currentEntry kind];
    } else if (AFIsImageExtension(extension)) {
        detail = AFLocalized(@"Loading...");
    } else {
        detail = [NSString stringWithFormat:@"%@ - %@", [currentEntry kind], AFFormatByteCount([currentEntry size])];
    }
    [previewView setIcon:[currentEntry largeIcon] caption:name detail:detail];
}

// ---------------------------------------------------------------------------
// 画像の読み込み（読み込み係のスレッドとのやりとり）

- (void)requestImagesForPaths:(NSArray *)paths
{
    // requestedPaths はメインスレッドだけが触る。「頼んだが、まだ届いていない」パス
    [queueLock lock];
    // まだ読み始めていない前の要求は取り消す（遠くへ移ったら要らない）。並びも今の要求どおりに
    [requestedPaths minusSet:[NSSet setWithArray:queue]];
    [queue removeAllObjects];
    NSEnumerator *e = [paths objectEnumerator];
    NSString *path;
    while ((path = [e nextObject]) != nil) {
        if ([imageCache objectForKey:path] == nil && ![requestedPaths containsObject:path]) {
            [queue addObject:path];
            [requestedPaths addObject:path];
        }
    }
    [queueLock unlockWithCondition:([queue count] > 0 ? 1 : 0)];
}

- (void)worker:(id)unused
{
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        [queueLock lockWhenCondition:1];
        NSString *path = [[[queue objectAtIndex:0] retain] autorelease];
        [queue removeObjectAtIndex:0];
        int size = maxPixelSize;
        [queueLock unlockWithCondition:([queue count] > 0 ? 1 : 0)];

        NSImage *image = AFLoadScaledImage(path, size);
        NSArray *result = [NSArray arrayWithObjects:path, (image != nil ? (id)image : (id)[NSNull null]), nil];
        [self performSelectorOnMainThread:@selector(imageLoaded:) withObject:result waitUntilDone:NO];
        [pool release];
    }
}

- (void)imageLoaded:(NSArray *)result
{
    NSString *path = [result objectAtIndex:0];
    id image = [result objectAtIndex:1];
    [requestedPaths removeObject:path];
    if (image == [NSNull null]) {
        // 読めなかった: 今見ているものなら、アイコンのまま「読めない」ことを出す
        if ([path isEqualToString:currentPath]) {
            [previewView setIcon:[currentEntry largeIcon] caption:[currentEntry name]
                          detail:[NSString stringWithFormat:@"%@ - %@", [currentEntry kind],
                                  AFFormatByteCount([currentEntry size])]];
        }
        return;
    }
    [imageCache setObject:image forKey:path];
    [cacheOrder removeObject:path];
    [cacheOrder addObject:path];
    while ([cacheOrder count] > kImageCacheLimit) {
        NSString *oldest = [cacheOrder objectAtIndex:0];
        if ([oldest isEqualToString:currentPath] && [cacheOrder count] > 1) {
            oldest = [cacheOrder objectAtIndex:1];
        }
        [imageCache removeObjectForKey:oldest];
        [cacheOrder removeObject:oldest];
    }
    if ([path isEqualToString:currentPath] && [self isVisible]) {
        [previewView setImage:image];
    }
}

@end
