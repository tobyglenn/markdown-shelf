//
//  MPDocumentWindowTestSupport.h
//  MarkdownShelfTests
//
//  Shared helpers for tests that need an MPDocument whose nib is loaded.
//

#import <Cocoa/Cocoa.h>
#import "MPDocument.h"
#import "MPPreviewView.h"
#import "MPPreviewResources.h"

/// Creates the document's window controller if needed and loads its window
/// (never ordered front), after clearing the split-view frames that untitled
/// documents autosave under "Untitled", so each test starts from the nib's
/// both-panes layout. Returns the window, or nil if none could be loaded.
static inline NSWindow *MPLoadDocumentWindow(MPDocument *document)
{
    if (!document.fileURL)
        [[NSUserDefaults standardUserDefaults]
            removeObjectForKey:@"NSSplitView Subview Frames Untitled"];
    if (document.windowControllers.count == 0)
        [document makeWindowControllers];
    NSWindow *window = document.windowControllers.firstObject.window;
    [window.contentView layoutSubtreeIfNeeded];
    return window;
}

/// Runs the main run loop until condition returns YES or timeout passes;
/// returns whether it did. A condition that asks the preview something runs
/// the run loop itself, so it is not checked again once it has held.
static inline BOOL MPRunLoopUntil(NSTimeInterval timeout,
                                  BOOL (^condition)(void))
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition())
    {
        if ([deadline timeIntervalSinceNow] <= 0)
            return NO;
        [[NSRunLoop currentRunLoop]
            runMode:NSDefaultRunLoopMode
         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return YES;
}

/// Evaluates an expression in the preview's page and waits for its value.
static inline id MPPreviewEvaluate(MPPreviewView *preview, NSString *script)
{
    if (!preview)
        return nil;
    __block id value = nil;
    __block BOOL done = NO;
    [preview callScript:@"return (0, eval)(script);"
              arguments:@{@"script": script} completion:^(id result) {
        value = result;
        done = YES;
    }];
    MPRunLoopUntil(10.0, ^BOOL{ return done; });
    return value;
}

/// Loads a page and waits until `ready`, an expression in it, is true.
static inline BOOL MPPreviewLoad(MPPreviewView *preview, NSString *html,
                                 NSURL *baseURL, NSString *ready)
{
    [preview loadHTML:html baseURL:baseURL scrollTop:0.0];
    NSString *script = [NSString stringWithFormat:
        @"document.readyState === 'complete' && !!(%@)", ready ?: @"true"];
    return MPRunLoopUntil(20.0, ^BOOL{
        return !preview.loading
            && [MPPreviewEvaluate(preview, script) boolValue];
    });
}
