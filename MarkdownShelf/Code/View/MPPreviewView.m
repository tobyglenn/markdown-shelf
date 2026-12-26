//
//  MPPreviewView.m
//  Markdown Shelf
//

#import "MPPreviewView.h"
#import "MPPreviewResources.h"
#import "NSColor+HTML.h"

static NSString * const kMPPreviewMessageName = @"preview";
static NSString * const kMPMenuReload = @"WKMenuItemIdentifierReload";
static NSString * const kMPMenuOpenLink = @"WKMenuItemIdentifierOpenLink";

static NSString * const kMPReplaceBodyJS =
    @"var y = window.scrollY;"
     "function updated() {"
     "  window.scrollTo(0, y);"
     "  document.dispatchEvent(new Event('preview-updated'));"
     "}"
     "document.body.innerHTML = html;"
     "if (window.Prism) Prism.highlightAll();"
     "if (typeof window.markdownShelfInitTaskList === 'function')"
     "  window.markdownShelfInitTaskList();"
     "if (typeof window.markdownShelfInitTableResize === 'function')"
     "  window.markdownShelfInitTableResize();"
     "if (window.MathJax && MathJax.Hub) {"
     "  MathJax.Hub.Queue(['Typeset', MathJax.Hub]);"
     "  MathJax.Hub.Queue(updated);"
     "}"
     "updated();"
     "return true;";

static NSString * const kMPAfterTypesettingJS =
    @"if (window.MathJax && MathJax.Hub)"
     "  await new Promise(function (done) {"
     "    MathJax.Hub.Queue(function () { done(); });"
     "  });"
     "return true;";

// Scripts, styles and code blocks are not text to count.
static NSString * const kMPTextJS =
    @"function collect(node, into) {"
     "  for (var n = node.firstChild; n; n = n.nextSibling) {"
     "    if (n.nodeType === 3 || n.nodeType === 4) {"
     "      into.push(n.nodeValue);"
     "    } else if (n.nodeType === 1) {"
     "      var tag = n.tagName.toUpperCase();"
     "      if (tag === 'SCRIPT' || tag === 'STYLE') continue;"
     "      if (tag !== 'CODE') { collect(n, into); continue; }"
     "      if (n.parentElement.tagName === 'PRE') continue;"
     "      var code = [];"
     "      collect(n, code);"
     "      into.push(code);"
     "    }"
     "  }"
     "}"
     "var text = [];"
     "if (document.body) collect(document.body, text);"
     "return text;";


#pragma mark - Web View

@interface MPPreviewWebView : WKWebView
@property (weak) MPPreviewView *owner;
@property BOOL openingLink;
@end


@implementation MPPreviewWebView

// A file dropped on the preview would replace the page.
- (void)registerForDraggedTypes:(NSArray<NSPasteboardType> *)types
{
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event
{
    [super willOpenMenu:menu withEvent:event];
    NSSet *unusable = [NSSet setWithObjects:
        @"WKMenuItemIdentifierOpenLinkInNewWindow",
        @"WKMenuItemIdentifierOpenImageInNewWindow",
        @"WKMenuItemIdentifierOpenFrameInNewWindow",
        @"WKMenuItemIdentifierOpenMediaInNewWindow",
        @"WKMenuItemIdentifierDownloadLinkedFile",
        @"WKMenuItemIdentifierDownloadImage",
        @"WKMenuItemIdentifierDownloadMedia", nil];
    for (NSMenuItem *item in [menu.itemArray copy])
    {
        if ([item.identifier isEqualToString:kMPMenuReload])
        {
            item.target = self;
            item.action = @selector(reloadFromMenu:);
        }
        else if ([unusable containsObject:item.identifier])
        {
            [menu removeItem:item];
        }
    }
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(menuWillSendAction:)
               name:NSMenuWillSendActionNotification object:menu];
}

- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event
{
    [super didCloseMenu:menu withEvent:event];
    // The menu sends its action after it closes.
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            removeObserver:self name:NSMenuWillSendActionNotification
                    object:menu];
    });
}

// Open Link reaches the navigation delegate as if the page had started it.
- (void)menuWillSendAction:(NSNotification *)notification
{
    NSMenuItem *item = notification.userInfo[@"MenuItem"];
    self.openingLink = [item.identifier isEqualToString:kMPMenuOpenLink];
}

- (void)reloadFromMenu:(id)sender
{
    [self.owner.delegate previewReloadRequested:self.owner];
}

@end


#pragma mark - Messages

// WKUserContentController keeps its handlers alive, and the web view keeps it.
@interface MPPreviewMessageHandler : NSObject <WKScriptMessageHandler>
@property (weak) id<WKScriptMessageHandler> target;
@end

@implementation MPPreviewMessageHandler

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
{
    [self.target userContentController:controller
               didReceiveScriptMessage:message];
}

@end


#pragma mark - Preview

@interface MPPreviewView () <WKNavigationDelegate, WKScriptMessageHandler>
{
    // As the page reports them, in CSS pixels.
    CGFloat _pageY;
    CGFloat _pageHeight;
    CGFloat _pageVisibleHeight;
    NSArray<NSNumber *> *_pageYs;
}
@property (strong) MPPreviewWebView *page;
@property (strong) MPPreviewResources *resources;
@property (strong) NSArray<NSNumber *> *referenceKinds;
@property (strong) NSColor *pageBackgroundColor;
@property (strong) NSURL *pageURL;
@property (strong) WKNavigation *navigation;
@end


@implementation MPPreviewView

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self)
        [self setUpPage];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super initWithCoder:coder];
    if (self)
        [self setUpPage];
    return self;
}

- (void)setUpPage
{
    _zoom = 1.0;
    _pageYs = @[];
    _referenceKinds = @[];
    _resources = [[MPPreviewResources alloc] init];

    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    [config setURLSchemeHandler:_resources
                   forURLScheme:MPPreviewResources.scheme];
    MPPreviewMessageHandler *handler = [[MPPreviewMessageHandler alloc] init];
    handler.target = self;
    [config.userContentController
        addScriptMessageHandler:handler
                   contentWorld:WKContentWorld.defaultClientWorld
                           name:kMPPreviewMessageName];

    _page = [[MPPreviewWebView alloc] initWithFrame:self.bounds
                                      configuration:config];
    _page.owner = self;
    _page.navigationDelegate = self;
    _page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_page];
}

- (WKWebView *)webView
{
    return self.page;
}

- (BOOL)loading
{
    return self.navigation != nil;
}


#pragma mark - Measurements

- (CGFloat)contentHeight
{
    return ceil(_pageHeight * self.zoom);
}

- (CGFloat)visibleHeight
{
    return ceil(_pageVisibleHeight * self.zoom);
}

- (CGFloat)scrollTop
{
    return _pageY * self.zoom;
}

- (NSArray<NSNumber *> *)referenceYs
{
    if (self.zoom == 1.0)
        return _pageYs;
    NSMutableArray *ys = [NSMutableArray arrayWithCapacity:_pageYs.count];
    for (NSNumber *y in _pageYs)
        [ys addObject:@(y.doubleValue * self.zoom)];
    return ys;
}

- (void)setScrollTop:(CGFloat)scrollTop
{
    CGFloat y = MAX(0, MIN(scrollTop / self.zoom,
                           _pageHeight - _pageVisibleHeight));
    if (!isfinite(y) || fabs(y - _pageY) < 0.25)
        return;
    _pageY = y;
    [self.page evaluateJavaScript:
        [NSString stringWithFormat:@"previewScrollTo(%f)", y]
                          inFrame:nil
                   inContentWorld:WKContentWorld.defaultClientWorld
                completionHandler:nil];
}

- (void)setZoom:(CGFloat)zoom
{
    if (zoom <= 0.0 || zoom == _zoom)
        return;
    _zoom = zoom;
    self.page.pageZoom = zoom;
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
{
    NSDictionary *body = message.body;
    if (!message.frameInfo.isMainFrame
            || ![body isKindOfClass:[NSDictionary class]])
        return;
    NSString *type = body[@"type"];
    _pageY = [body[@"y"] doubleValue];
    _pageHeight = [body[@"height"] doubleValue];
    _pageVisibleHeight = [body[@"visible"] doubleValue];

    if ([type isEqualToString:@"layout"])
    {
        _pageYs = body[@"ys"];
        self.referenceKinds = body[@"kinds"];
        self.pageBackgroundColor =
            [NSColor colorWithHTMLName:body[@"background"]];
        [self.delegate previewLayoutDidChange:self];
    }
    else if ([type isEqualToString:@"scrollStart"])
        [self.delegate previewWillStartUserScroll:self];
    else if ([type isEqualToString:@"scroll"])
        [self.delegate previewDidUserScroll:self];
    else if ([type isEqualToString:@"scrollEnd"])
        [self.delegate previewDidEndUserScroll:self];
}


#pragma mark - Content

- (void)loadHTML:(NSString *)html baseURL:(NSURL *)baseURL
       scrollTop:(CGFloat)scrollTop
{
    static NSString *bridge = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        NSBundle *bundle = [NSBundle mainBundle];
        NSString *(^script)(NSString *) = ^(NSString *name) {
            NSURL *url = [bundle URLForResource:name withExtension:@"js"];
            return url ? [NSString stringWithContentsOfURL:url
                encoding:NSUTF8StringEncoding error:NULL] : nil;
        };
        bridge = [script(@"preview-bridge")
            stringByReplacingOccurrencesOfString:@"/*REFERENCE_POINTS*/null"
            withString:script(@"updateHeaderLocations") ?: @"null"];
    });

    WKUserContentController *controller =
        self.page.configuration.userContentController;
    [controller removeAllUserScripts];
    if (bridge)
    {
        NSString *start = [NSString stringWithFormat:@"%f",
                           MAX(0.0, scrollTop / self.zoom)];
        NSString *source = [bridge
            stringByReplacingOccurrencesOfString:@"/*INITIAL_Y*/0"
                                      withString:start];
        [controller addUserScript:[[WKUserScript alloc]
            initWithSource:source
             injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
          forMainFrameOnly:YES
            inContentWorld:WKContentWorld.defaultClientWorld]];
    }

    self.pageURL = [MPPreviewResources previewURLForURL:baseURL];
    self.navigation =
        [self.page loadHTMLString:[MPPreviewResources previewHTMLForHTML:html]
                          baseURL:self.pageURL];
}

- (void)callScript:(NSString *)body
         arguments:(NSDictionary<NSString *,id> *)arguments
        completion:(void (^)(id))completion
{
    [self.page callAsyncJavaScript:body arguments:arguments inFrame:nil
                    inContentWorld:WKContentWorld.pageWorld
                 completionHandler:^(id result, NSError *error) {
        if (error)
            NSLog(@"The preview could not run a script: %@", error);
        if (completion)
            completion(result == [NSNull null] ? nil : result);
    }];
}

- (void)replaceBody:(NSString *)html completion:(void (^)(BOOL))completion
{
    [self callScript:kMPReplaceBodyJS
           arguments:@{@"html": [MPPreviewResources previewHTMLForHTML:html]}
          completion:^(id result) {
        completion([result boolValue]);
    }];
}

- (void)performAfterTypesetting:(void (^)(void))completion
{
    [self callScript:kMPAfterTypesettingJS arguments:nil
          completion:^(id result) {
        completion();
    }];
}

- (void)getTextWithCompletion:(void (^)(NSArray *))completion
{
    [self callScript:kMPTextJS arguments:nil completion:^(id result) {
        completion([result isKindOfClass:[NSArray class]] ? result : @[]);
    }];
}

- (void)clearSelection
{
    [self callScript:@"window.getSelection().removeAllRanges();"
           arguments:nil completion:nil];
}

- (NSPrintOperation *)printOperationWithPrintInfo:(NSPrintInfo *)info
{
    NSPrintOperation *operation =
        [self.page printOperationWithPrintInfo:info];
    // WebKit gives its printing view no size, and nothing is drawn without one.
    operation.view.frame = NSMakeRect(0, 0, info.paperSize.width,
                                      info.paperSize.height);
    return operation;
}


#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView
        decidePolicyForNavigationAction:(WKNavigationAction *)action
        decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
    NSURL *url = action.request.URL;
    BOOL clicked = action.navigationType == WKNavigationTypeLinkActivated
        || self.page.openingLink;
    BOOL mainFrame = action.targetFrame.isMainFrame;
    self.page.openingLink = NO;

    // The page this view is loading.
    if (mainFrame && !clicked && self.navigation
            && [url.absoluteString isEqualToString:self.pageURL.absoluteString])
    {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    NSURL *target = [MPPreviewResources URLForPreviewURL:url];
    BOOL allowed = [self.delegate preview:self shouldGoToURL:target
                              linkClicked:clicked];
    // The app draws the page. Only a jump within it may move the main frame.
    if (mainFrame && ![[url.absoluteString componentsSeparatedByString:@"#"]
            .firstObject isEqualToString:[self.pageURL.absoluteString
                componentsSeparatedByString:@"#"].firstObject])
        allowed = NO;
    decisionHandler(allowed && action.targetFrame
                    ? WKNavigationActionPolicyAllow
                    : WKNavigationActionPolicyCancel);
}

- (void)finishNavigation:(WKNavigation *)navigation
{
    // A load that another one replaced also ends, with an error.
    if (navigation != self.navigation)
        return;
    self.navigation = nil;
    [self.delegate previewDidFinishLoading:self];
}

- (void)webView:(WKWebView *)webView
        didFinishNavigation:(WKNavigation *)navigation
{
    [self finishNavigation:navigation];
}

- (void)webView:(WKWebView *)webView
        didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self finishNavigation:navigation];
}

- (void)webView:(WKWebView *)webView
        didFailProvisionalNavigation:(WKNavigation *)navigation
        withError:(NSError *)error
{
    [self finishNavigation:navigation];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
    self.navigation = nil;
    [self.delegate previewDidLosePage:self];
}

@end
