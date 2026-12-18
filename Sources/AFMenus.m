// AFMenus.m

#import "AFMenus.h"
#import "AFFileEntry.h"   // AFLabelColor / AFLabelName

// ラベルの並び（Finder と同じ: なし・レッド・オレンジ・イエロー・グリーン・ブルー・パープル・グレイ）
static const int kLabelOrder[8] = { 0, 6, 7, 5, 2, 4, 3, 1 };

// ---------------------------------------------------------------------------
// ラベルの色を選ぶ丸の列

@implementation AFLabelPickerView

- (BOOL)isFlipped { return YES; }

- (void)setTarget:(id)aTarget action:(SEL)anAction
{
    target = aTarget;   // retain しない（パネルが持ち主）
    action = anAction;
}

- (void)setCurrentLabel:(int)label
{
    current = label;
    [self setNeedsDisplay:YES];
}

- (NSRect)rectForIndex:(int)i
{
    return NSMakeRect(2 + i * 20, 2, 14, 14);
}

- (void)drawRect:(NSRect)dirty
{
    int i;
    for (i = 0; i < 8; i++) {
        NSRect r = [self rectForIndex:i];
        int label = kLabelOrder[i];
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:r];
        NSColor *color = AFLabelColor(label);
        if (color != nil) {
            [color set];
            [circle fill];
            [[color shadowWithLevel:0.25] set];
            [circle setLineWidth:1.0];
            [circle stroke];
        } else {
            // 「なし」は灰色の丸に ✕
            [[NSColor colorWithCalibratedWhite:0.5 alpha:1.0] set];
            [circle setLineWidth:1.0];
            [circle stroke];
            NSBezierPath *cross = [NSBezierPath bezierPath];
            [cross moveToPoint:NSMakePoint(NSMinX(r) + 4, NSMinY(r) + 4)];
            [cross lineToPoint:NSMakePoint(NSMaxX(r) - 4, NSMaxY(r) - 4)];
            [cross moveToPoint:NSMakePoint(NSMaxX(r) - 4, NSMinY(r) + 4)];
            [cross lineToPoint:NSMakePoint(NSMinX(r) + 4, NSMaxY(r) - 4)];
            [cross setLineWidth:1.2];
            [cross stroke];
        }
        if (label == current) {
            // 今のラベルは外側に枠
            NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(r, -2, -2)];
            [[NSColor colorWithCalibratedWhite:0.35 alpha:1.0] set];
            [ring setLineWidth:1.0];
            [ring stroke];
        }
    }
}

// 押したときではなく離したときに決める（メニューの中では、離したときに知らせが来る）
- (void)mouseDown:(NSEvent *)event
{
}

- (void)mouseUp:(NSEvent *)event
{
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    int i;
    for (i = 0; i < 8; i++) {
        if (NSPointInRect(point, NSInsetRect([self rectForIndex:i], -2, -2))) {
            // メニューの中なら、先にメニューを閉じる（10.5 以降）
            if ([self respondsToSelector:@selector(enclosingMenuItem)]) {
                NSMenuItem *item = [self enclosingMenuItem];
                if (item != nil) [[item menu] cancelTracking];
            }
            [target performSelector:action withObject:[NSNumber numberWithInt:kLabelOrder[i]]];
            return;
        }
    }
}

@end


NSMenu *AFMakeLabelMenu(void)
{
    // Finder の色の並び: なし・レッド・オレンジ・イエロー・グリーン・ブルー・パープル・グレイ
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:AFLocalized(@"Label:")] autorelease];
    int order[8] = { 0, 6, 7, 5, 2, 4, 3, 1 };
    int i;
    for (i = 0; i < 8; i++) {
        NSMenuItem *item = [menu addItemWithTitle:AFLabelName(order[i]) action:@selector(applyLabel:)
                                    keyEquivalent:@""];
        [item setTag:order[i]];
        // 色の丸（「なし」は灰色の枠だけ）
        NSImage *swatch = [[[NSImage alloc] initWithSize:NSMakeSize(12, 12)] autorelease];
        [swatch lockFocus];
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(1, 1, 10, 10)];
        NSColor *color = AFLabelColor(order[i]);
        if (color != nil) {
            [color set];
            [circle fill];
        }
        [[NSColor colorWithCalibratedWhite:0.45 alpha:1.0] set];
        [circle setLineWidth:1.0];
        [circle stroke];
        [swatch unlockFocus];
        [item setImage:swatch];
    }
    return menu;
}

NSMenu *AFMakeArrangeMenu(BOOL withKeys)
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:AFLocalized(@"Arrange By")] autorelease];
    NSArray *titles = [NSArray arrayWithObjects:@"Name", @"Date Modified", @"Date Created", @"Size", @"Kind", @"Label", nil];
    NSArray *keys = [NSArray arrayWithObjects:@"name", @"date", @"created", @"size", @"kind", @"label", nil];
    NSArray *shortcuts = [NSArray arrayWithObjects:@"1", @"2", @"3", @"4", @"5", @"6", nil];
    NSUInteger i;
    for (i = 0; i < [titles count]; i++) {
        NSMenuItem *item = [menu addItemWithTitle:AFLocalized([titles objectAtIndex:i]) action:@selector(arrangeBy:)
                                    keyEquivalent:(withKeys ? [shortcuts objectAtIndex:i] : @"")];
        if (withKeys) [item setKeyEquivalentModifierMask:(NSControlKeyMask | NSCommandKeyMask)];
        [item setRepresentedObject:[keys objectAtIndex:i]];
    }
    return menu;
}

NSMenuItem *AFMakeLabelPickerMenuItem(id target, SEL action, int currentLabel)
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:AFLocalized(@"Label:") action:NULL keyEquivalent:@""] autorelease];
    NSFont *font = [NSFont menuFontOfSize:0];
    CGFloat textHeight = ceil([font ascender] - [font descender]) + 2;
    NSView *container = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 200, textHeight + 26)] autorelease];
    NSTextField *title = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 24, 170, textHeight)] autorelease];
    [title setStringValue:AFLocalized(@"Label:")];
    [title setEditable:NO];
    [title setSelectable:NO];
    [title setBordered:NO];
    [title setDrawsBackground:NO];
    [title setFont:font];
    [container addSubview:title];
    AFLabelPickerView *picker = [[[AFLabelPickerView alloc] initWithFrame:NSMakeRect(20, 4, 164, 18)] autorelease];
    [picker setTarget:target action:action];
    [picker setCurrentLabel:currentLabel];
    [container addSubview:picker];
    [item setView:container];
    return item;
}
