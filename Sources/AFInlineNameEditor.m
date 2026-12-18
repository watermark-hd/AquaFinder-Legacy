// AFInlineNameEditor.m

#import "AFInlineNameEditor.h"

static AFInlineNameEditor *gCurrentEditor = nil;
static CGFloat gFontSize = 12.0;

@interface AFInlineNameEditor (Private)
- (void)finish;
@end

@implementation AFInlineNameEditor

+ (void)editName:(NSString *)name inView:(NSView *)view rect:(NSRect)rect
       multiline:(BOOL)multiline target:(id)aTarget action:(SEL)anAction context:(id)aContext
{
    [self finishEditing];

    AFInlineNameEditor *editor = [[AFInlineNameEditor alloc] init];   // 終わったら自分で release
    editor->hostView = [view retain];
    editor->originalName = [name copy];
    editor->target = [aTarget retain];
    editor->action = anAction;
    editor->context = [aContext retain];
    gCurrentEditor = editor;

    NSTextField *field = [[NSTextField alloc] initWithFrame:rect];
    editor->field = field;
    [field setStringValue:name];
    [field setFont:[NSFont systemFontOfSize:gFontSize]];
    gFontSize = 12.0;   // 次も指定がなければ 12pt
    [field setBordered:YES];
    [field setBezeled:NO];
    [field setEditable:YES];
    [field setDrawsBackground:YES];
    [field setBackgroundColor:[NSColor whiteColor]];
    [field setAlignment:(multiline ? NSCenterTextAlignment : NSLeftTextAlignment)];
    [[field cell] setWraps:multiline];
    [[field cell] setScrollable:!multiline];
    [field setDelegate:(id)editor];
    [view addSubview:field];

    [[view window] makeFirstResponder:field];
    // 拡張子より前だけを選ぶ（Finder と同じ）
    NSText *text = [field currentEditor];
    NSString *extension = [name pathExtension];
    if (text != nil) {
        if ([extension length] > 0 && [extension length] < [name length] - 1) {
            [text setSelectedRange:NSMakeRange(0, [name length] - [extension length] - 1)];
        } else {
            [text setSelectedRange:NSMakeRange(0, [name length])];
        }
    }
}

+ (void)setFontSize:(CGFloat)size
{
    gFontSize = size;
}

+ (void)finishEditing
{
    if (gCurrentEditor != nil) [gCurrentEditor finish];
}

+ (BOOL)isEditing
{
    return gCurrentEditor != nil;
}

- (void)dealloc
{
    [field release];
    [hostView release];
    [originalName release];
    [target release];
    [context release];
    [super dealloc];
}

// Return で確定、esc で取り消し（どちらも入力欄から出て、元の表示にキー入力を戻す）
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (command == @selector(cancelOperation:)) {
        cancelled = YES;
        [self finish];
        return YES;
    }
    if (command == @selector(insertNewline:)) {
        [self finish];
        return YES;
    }
    return NO;
}

// 入力欄の外をクリックしたなど
- (void)controlTextDidEndEditing:(NSNotification *)note
{
    [self finish];
}

- (void)finish
{
    if (finished) return;
    finished = YES;
    if (gCurrentEditor == self) gCurrentEditor = nil;

    NSString *newName = [[[field stringValue] copy] autorelease];
    [field setDelegate:nil];
    NSWindow *window = [hostView window];
    BOOL hadFocus = ([window firstResponder] == [field currentEditor]);
    [field abortEditing];
    [field removeFromSuperview];
    if (hadFocus) [window makeFirstResponder:hostView];
    [hostView setNeedsDisplay:YES];

    if (!cancelled && ![newName isEqualToString:originalName] && [newName length] > 0) {
        [target performSelector:action withObject:newName withObject:context];
    }
    // 入力欄の通知の途中で呼ばれることがあるので、すぐには解放しない
    [self autorelease];
}

@end
