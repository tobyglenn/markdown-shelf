//
//  MPPreviewView.h
//  Markdown Shelf
//
//  The preview pane: a WKWebView that the document can scroll, measure, update
//  in place and print.
//

#import <WebKit/WebKit.h>
@class MPPreviewView;
@class MPPreviewResources;

NS_ASSUME_NONNULL_BEGIN

@protocol MPPreviewViewDelegate <NSObject>
/// The page and its resources have loaded, or could not be.
- (void)previewDidFinishLoading:(MPPreviewView *)preview;
/// The page went away and has to be loaded again.
- (void)previewDidLosePage:(MPPreviewView *)preview;
/// Whether the preview itself should go to `url`. File URLs are file: URLs
/// here. `clicked` is NO for a navigation that the page started.
- (BOOL)preview:(MPPreviewView *)preview shouldGoToURL:(nullable NSURL *)url
    linkClicked:(BOOL)clicked;
/// The layout changed: the heights, reference points or background.
- (void)previewLayoutDidChange:(MPPreviewView *)preview;
/// The reader scrolled. Scrolling by the app is not reported.
- (void)previewWillStartUserScroll:(MPPreviewView *)preview;
- (void)previewDidUserScroll:(MPPreviewView *)preview;
- (void)previewDidEndUserScroll:(MPPreviewView *)preview;
/// Reload was chosen from the preview's menu.
- (void)previewReloadRequested:(MPPreviewView *)preview;
@end


/// The page runs in another process, so its measurements are the last ones
/// that it sent. They are in points, at the current zoom, from the page's top.
@interface MPPreviewView : NSView

@property (weak, nullable) id<MPPreviewViewDelegate> delegate;
@property (readonly) WKWebView *webView;
@property (readonly) MPPreviewResources *resources;
@property (readonly) BOOL loading;

@property (nonatomic) CGFloat scrollTop;
@property (nonatomic) CGFloat zoom;
@property (readonly) CGFloat contentHeight;
@property (readonly) CGFloat visibleHeight;
@property (readonly) NSColor *pageBackgroundColor;

/// The points that scroll syncing lines up. See updateHeaderLocations.js.
@property (readonly) NSArray<NSNumber *> *referenceYs;
@property (readonly) NSArray<NSNumber *> *referenceKinds;

/// Loads a page and shows it from `scrollTop`.
- (void)loadHTML:(NSString *)html baseURL:(nullable NSURL *)baseURL
       scrollTop:(CGFloat)scrollTop;

/// Replaces the content of the page's body, keeping its position, styles and
/// scripts. The measurements are current when `completion` runs, but
/// MathJax may still be typesetting.
- (void)replaceBody:(NSString *)html completion:(void (^)(BOOL done))completion;

/// Runs `completion` once MathJax has nothing left to do, at once without it.
- (void)performAfterTypesetting:(void (^)(void))completion;

/// Runs a script's body in the page. `completion` gets what it returned.
- (void)callScript:(NSString *)body
         arguments:(nullable NSDictionary<NSString *, id> *)arguments
        completion:(nullable void (^)(id _Nullable result))completion;

/// The page's text, for counting. An array stands for an inline code element
/// and holds its pieces of text; everything else is a string.
- (void)getTextWithCompletion:(void (^)(NSArray *text))completion;

- (void)clearSelection;
- (NSPrintOperation *)printOperationWithPrintInfo:(NSPrintInfo *)info;

@end

NS_ASSUME_NONNULL_END
