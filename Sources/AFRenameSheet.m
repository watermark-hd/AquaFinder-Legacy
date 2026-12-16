// AFRenameSheet.m

#import "AFRenameSheet.h"

@implementation AFRenameSheet

+ (void)beginWithName:(NSString *)name forWindow:(NSWindow *)window
               target:(id)aTarget selector:(SEL)aSelector context:(id)aContext
{
    AFRenameSheet *sheet = [[AFRenameSheet alloc] init];   // シートが閉じたら自分で release する
    sheet->target = [aTarget retain];
    sheet->selector = aSelector;
    sheet->context = [aContext retain];

    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 360, 112)
                                                styleMask:NSTitledWindowMask
                                                  backing:NSBackingStoreBuffered defer:YES];
    sheet->panel = panel;
    NSView *content = [panel contentView];

    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(18, 74, 324, 18)] autorelease];
    [label setStringValue:AFLocalized(@"New name:")];
    [label setEditable:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:[NSFont systemFontOfSize:12]];
    [content addSubview:label];

    sheet->field = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 48, 320, 22)];
    [sheet->field setStringValue:name];
    [content addSubview:sheet->field];

    NSButton *ok = [[[NSButton alloc] initWithFrame:NSMakeRect(252, 10, 94, 32)] autorelease];
    [ok setTitle:AFLocalized(@"OK")];
    [ok setBezelStyle:NSRoundedBezelStyle];
    [ok setKeyEquivalent:@"\r"];
    [ok setTarget:sheet];
    [ok setAction:@selector(confirm:)];
    [content addSubview:ok];

    NSButton *cancel = [[[NSButton alloc] initWithFrame:NSMakeRect(158, 10, 94, 32)] autorelease];
    [cancel setTitle:AFLocalized(@"Cancel")];
    [cancel setBezelStyle:NSRoundedBezelStyle];
    [cancel setKeyEquivalent:@"\033"];
    [cancel setTarget:sheet];
    [cancel setAction:@selector(cancel:)];
    [content addSubview:cancel];

    [panel setInitialFirstResponder:sheet->field];
    [NSApp beginSheet:panel modalForWindow:window modalDelegate:sheet
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:) contextInfo:NULL];

    // 拡張子より前だけを選んだ状態にする（Finder と同じ）
    [panel makeFirstResponder:sheet->field];
    NSText *editor = [sheet->field currentEditor];
    NSString *extension = [name pathExtension];
    NSUInteger selectLength = [name length];
    if ([extension length] > 0 && [extension length] < [name length] - 1) {
        selectLength = [name length] - [extension length] - 1;
    }
    [editor setSelectedRange:NSMakeRange(0, selectLength)];
}

- (void)dealloc
{
    [panel release];
    [field release];
    [target release];
    [context release];
    [super dealloc];
}

- (void)confirm:(id)sender
{
    [NSApp endSheet:panel returnCode:NSOKButton];
}

- (void)cancel:(id)sender
{
    [NSApp endSheet:panel returnCode:NSCancelButton];
}

- (void)sheetDidEnd:(NSWindow *)sheetWindow returnCode:(NSInteger)returnCode contextInfo:(void *)info
{
    [sheetWindow orderOut:nil];
    if (returnCode == NSOKButton) {
        [target performSelector:selector withObject:[field stringValue] withObject:context];
    }
    [self release];
}

@end
