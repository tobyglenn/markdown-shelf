//
//  MPPreviewViewTests.m
//  MarkdownShelfTests
//
//  The preview runs its page in another process. These tests load real pages
//  and check what the document relies on: local files, positions, zoom, body
//  replacement, text counts, links and printing.
//

#import <XCTest/XCTest.h>
#import <PDFKit/PDFKit.h>
#import "MPDocumentWindowTestSupport.h"
#import "MPPreferences.h"
#import "MPTextCount.h"

@interface MPDocument (PreviewViewTesting)
@property (weak) MPPreviewView *preview;
@property (unsafe_unretained) NSTextView *editor;
@property (strong) NSURL *pdfExportURL;
- (void)printDocumentWithSettings:(NSDictionary *)settings
                   showPrintPanel:(BOOL)showPrintPanel delegate:(id)delegate
                 didPrintSelector:(SEL)selector contextInfo:(void *)context;
@end

@interface MPPreviewViewTests : XCTestCase <MPPreviewViewDelegate>
@property (strong) NSWindow *window;
@property (strong) MPPreviewView *preview;
@property (strong) NSURL *folder;
@property (strong) NSMutableArray<NSString *> *events;
@property (strong) NSURL *askedURL;
@property BOOL askedClicked;
@property BOOL answer;
@end


@implementation MPPreviewViewTests

- (void)setUp
{
    [super setUp];
    self.window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 500, 400)
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed = NO;
    self.preview =
        [[MPPreviewView alloc] initWithFrame:NSMakeRect(0, 0, 500, 400)];
    self.window.contentView = self.preview;
    self.preview.delegate = self;
    self.events = [NSMutableArray array];

    self.folder = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
        URLByAppendingPathComponent:[@"preview é " stringByAppendingString:
                                     NSUUID.UUID.UUIDString] isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:self.folder
        withIntermediateDirectories:YES attributes:nil error:NULL];
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:40 pixelsHigh:30
                   bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0
                    bitsPerPixel:0];
    [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
        writeToURL:[self.folder URLByAppendingPathComponent:@"my image.png"]
        atomically:YES];
}

- (void)tearDown
{
    [[NSFileManager defaultManager] removeItemAtURL:self.folder error:NULL];
    [self.window close];
    self.preview = nil;
    self.window = nil;
    [super tearDown];
}

- (void)previewDidFinishLoading:(MPPreviewView *)preview {}
- (void)previewDidLosePage:(MPPreviewView *)preview {}
- (void)previewLayoutDidChange:(MPPreviewView *)preview {}
- (void)previewReloadRequested:(MPPreviewView *)preview {}
- (void)previewWillStartUserScroll:(MPPreviewView *)preview
{ [self.events addObject:@"start"]; }
- (void)previewDidUserScroll:(MPPreviewView *)preview
{ [self.events addObject:@"scroll"]; }
- (void)previewDidEndUserScroll:(MPPreviewView *)preview
{ [self.events addObject:@"end"]; }
- (BOOL)preview:(MPPreviewView *)preview shouldGoToURL:(NSURL *)url
    linkClicked:(BOOL)clicked
{
    self.askedURL = url;
    self.askedClicked = clicked;
    return self.answer;
}

- (NSURL *)documentURL
{
    return [self.folder URLByAppendingPathComponent:@"doc.md"];
}

- (void)loadBody:(NSString *)body
{
    NSString *html = [NSString stringWithFormat:
        @"<!DOCTYPE html><html><head><meta http-equiv=\"Content-Security-Policy\""
         " content=\"default-src 'none'; img-src data: file:; style-src 'self'"
         " 'unsafe-inline' file:; script-src 'self' file: 'unsafe-eval';"
         " connect-src http: https:\"><style>body{margin:0}</style></head>"
         "<body>%@</body></html>", body];
    XCTAssertTrue(MPPreviewLoad(self.preview, html, self.documentURL, nil));
}

- (void)loadTallPage
{
    [self loadBody:@"<h1 style=\"margin:0\">Top</h1>"
                    "<div style=\"height:1000px\"></div><h2>Middle</h2>"
                    "<div style=\"height:3000px\"></div>"];
}


#pragma mark - Files

- (void)testFileURLsRoundTrip
{
    for (NSString *path in @[@"/a b/c#d/é?.md", @"/plain.md", @"/100%/x.md"])
    {
        NSURL *url = [NSURL fileURLWithPath:path isDirectory:NO];
        NSURL *shown = [MPPreviewResources previewURLForURL:url];
        XCTAssertEqualObjects(shown.scheme, MPPreviewResources.scheme);
        XCTAssertEqualObjects([MPPreviewResources URLForPreviewURL:shown], url);
    }
    NSURL *web = [NSURL URLWithString:@"https://example.com/a"];
    XCTAssertEqualObjects([MPPreviewResources previewURLForURL:web], web);
    XCTAssertEqualObjects([MPPreviewResources URLForPreviewURL:web], web);
    XCTAssertNil([MPPreviewResources URLForPreviewURL:
                  [MPPreviewResources previewURLForURL:nil]]);
}

- (void)testOnlyURLsInTagsAreRewritten
{
    NSString *html = @"<p title=\"a > b\">see file:///etc/x</p>"
        "<img alt=\"1 > 0\" src=\"file:///a%20b.png\"><a href='file:///c.md'>c</a>";
    NSString *shown = [MPPreviewResources previewHTMLForHTML:html];
    XCTAssertTrue([shown containsString:@"see file:///etc/x"], @"%@", shown);
    XCTAssertTrue([shown containsString:
        @"src=\"markdownshelf-file://local/a%20b.png\""], @"%@", shown);
    XCTAssertTrue([shown containsString:
        @"href='markdownshelf-file://local/c.md'"], @"%@", shown);
}

- (void)testLocalImagesLoad
{
    NSURL *image = [self.folder URLByAppendingPathComponent:@"my image.png"];
    [self loadBody:[NSString stringWithFormat:
        @"<img src=\"my%%20image.png\"><img src=\"%@\"><img src=\"none.png\">",
        image.absoluteString]];
    XCTAssertEqualObjects(MPPreviewEvaluate(self.preview,
        @"[].map.call(document.images, function (i) { return i.naturalWidth; })"
         ".join()"), @"40,40,0");
}

- (void)testScriptsCannotReadFiles
{
    [@"secret" writeToURL:[self.folder URLByAppendingPathComponent:@"s.txt"]
               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [self loadBody:@"x"];
    __block id read = nil;
    [self.preview callScript:
        @"try { return await (await fetch('s.txt')).text(); }"
         "catch (e) { return 'refused'; }" arguments:nil
                  completion:^(id result) { read = result ?: @"none"; }];
    XCTAssertTrue(MPRunLoopUntil(10.0, ^BOOL{ return read != nil; }));
    XCTAssertEqualObjects(read, @"refused");
}


#pragma mark - Position

- (void)testMeasuresAndScrolls
{
    [self loadTallPage];
    XCTAssertEqualWithAccuracy(self.preview.visibleHeight, 400.0, 1.0);
    XCTAssertGreaterThan(self.preview.contentHeight, 4000.0);
    XCTAssertEqualObjects(self.preview.referenceKinds, (@[@1, @2]));

    self.preview.scrollTop = 900.0;
    XCTAssertEqual(self.preview.scrollTop, 900.0);
    XCTAssertEqualObjects(MPPreviewEvaluate(self.preview, @"window.scrollY"),
                          @900);
    MPRunLoopUntil(0.4, ^BOOL{ return NO; });
    XCTAssertEqualObjects(self.events, @[],
                          @"the app's own scrolling is not the reader's");
}

- (void)testReaderScrollIsReported
{
    [self loadTallPage];
    MPPreviewEvaluate(self.preview, @"window.scrollTo(0, 500), 1");
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{
        return [self.events.lastObject isEqualToString:@"end"];
    }));
    XCTAssertEqualObjects(self.events.firstObject, @"start");
    XCTAssertTrue([self.events containsObject:@"scroll"]);
    XCTAssertEqual(self.preview.scrollTop, 500.0);
}

- (void)testLoadStartsWhereAsked
{
    NSString *html = @"<html><body><div style=\"height:3000px\">x</div></body></html>";
    [self.preview loadHTML:html baseURL:nil scrollTop:700.0];
    XCTAssertTrue(MPRunLoopUntil(10.0, ^BOOL{ return !self.preview.loading; }));
    XCTAssertEqualObjects(MPPreviewEvaluate(self.preview, @"window.scrollY"),
                          @700);
}

- (void)testZoomScalesMeasurements
{
    [self loadTallPage];
    double before = self.preview.referenceYs.lastObject.doubleValue;
    self.preview.zoom = 2.0;
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{
        return fabs(self.preview.visibleHeight - 400.0) < 2.0
            && self.preview.contentHeight > 8000.0;
    }));
    XCTAssertEqualWithAccuracy(self.preview.referenceYs.lastObject.doubleValue,
                               before * 2.0, 40.0);
    self.preview.scrollTop = 1000.0;
    XCTAssertEqualObjects(MPPreviewEvaluate(self.preview, @"window.scrollY"),
                          @500);
}

- (void)testReplacingTheBodyKeepsThePosition
{
    [self loadTallPage];
    self.preview.scrollTop = 800.0;
    __block BOOL done = NO;
    [self.preview replaceBody:@"<h3>New</h3><div style=\"height:5000px\"></div>"
                   completion:^(BOOL replaced) { done = replaced; }];
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{ return done; }));
    XCTAssertEqualObjects(self.preview.referenceKinds, @[@3],
                          @"the measurements are current by then");
    XCTAssertGreaterThan(self.preview.contentHeight, 5000.0);
    XCTAssertEqual(self.preview.scrollTop, 800.0);
    MPRunLoopUntil(0.4, ^BOOL{ return NO; });
    XCTAssertEqualObjects(self.events, @[]);
}


#pragma mark - Text

- (void)testCountsText
{
    [self loadBody:@"<p>one two</p><p><code>a b c</code> four</p>"
                    "<pre><code>not counted</code></pre>"];
    __block NSArray *text = nil;
    [self.preview getTextWithCompletion:^(NSArray *t) { text = t; }];
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{ return text != nil; }));
    MPTextCount count = MPTextCountForPreviewText(text);
    XCTAssertEqual(count.words, 4u, @"%@", text);
    XCTAssertEqual(count.charactersWithoutSpaces, 13u, @"%@", text);
}


#pragma mark - Links

- (void)testLinksAskWithFileURLs
{
    [self loadBody:@"<a id=\"a\" href=\"other%20file.md#part\">x</a>"];
    [self.preview callScript:@"document.getElementById('a').click();"
                   arguments:nil completion:nil];
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{ return self.askedURL != nil; }));
    XCTAssertEqualObjects(self.askedURL.absoluteString, [self.folder
        .absoluteString stringByAppendingString:@"other%20file.md#part"]);
}

- (void)testNoLinkReplacesThePage
{
    self.answer = YES;
    [self loadBody:@"<a id=\"a\" href=\"other.md\">x</a>"];
    [self.preview callScript:@"document.getElementById('a').click();"
                   arguments:nil completion:nil];
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{ return self.askedURL != nil; }));
    MPRunLoopUntil(0.3, ^BOOL{ return NO; });
    XCTAssertEqualObjects(
        MPPreviewEvaluate(self.preview, @"document.body.innerText.trim()"),
        @"x");
}

- (void)testFragmentLinksScroll
{
    self.answer = YES;
    [self loadBody:@"<a id=\"a\" href=\"#far\">x</a>"
                    "<div style=\"height:2000px\"></div><p id=\"far\">far</p>"
                    "<div style=\"height:2000px\"></div>"];
    [self.preview callScript:@"document.getElementById('a').click();"
                   arguments:nil completion:nil];
    XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{
        return self.preview.scrollTop > 1900.0;
    }));
}


#pragma mark - Printing

- (void)testPrintsPagesWithText
{
    NSMutableString *body = [NSMutableString string];
    for (int i = 0; i < 120; i++)
        [body appendFormat:@"<p>Paragraph %d of the document.</p>", i];
    [self loadBody:body];

    NSURL *pdf = [self.folder URLByAppendingPathComponent:@"out.pdf"];
    NSPrintInfo *info = [[NSPrintInfo sharedPrintInfo] copy];
    info.jobDisposition = NSPrintSaveJob;
    info.dictionary[NSPrintJobSavingURL] = pdf;
    NSPrintOperation *operation =
        [self.preview printOperationWithPrintInfo:info];
    operation.showsPrintPanel = NO;
    operation.showsProgressPanel = NO;
    [operation runOperationModalForWindow:self.window delegate:nil
                           didRunSelector:NULL contextInfo:NULL];
    XCTAssertTrue(MPRunLoopUntil(20.0, ^BOOL{
        return [[PDFDocument alloc] initWithURL:pdf].pageCount > 0;
    }), @"the PDF should be written");
    PDFDocument *document = [[PDFDocument alloc] initWithURL:pdf];
    XCTAssertGreaterThan(document.pageCount, 2u);
    XCTAssertTrue([document.string containsString:@"Paragraph 0 of"]);
    XCTAssertTrue([document.string containsString:@"Paragraph 119 of"]);
}


#pragma mark - In a document

/// A saved document with a link to its own last heading, shown in its window.
- (MPDocument *)documentWithInternalLink
{
    NSMutableString *text = [NSMutableString stringWithString:
        @"# Start\n\nGo to [the last part](#the-end) now.\n\n"];
    for (int i = 0; i < 80; i++)
        [text appendFormat:@"Paragraph %d of the document.\n\n", i];
    [text appendString:@"## The end\n\nLast line.\n"];
    [text writeToURL:self.documentURL atomically:YES
            encoding:NSUTF8StringEncoding error:NULL];

    NSError *error = nil;
    MPDocument *document =
        [[MPDocument alloc] initWithContentsOfURL:self.documentURL
            ofType:@"net.daringfireball.markdown" error:&error];
    XCTAssertNotNil(document, @"%@", error);
    [MPLoadDocumentWindow(document) setContentSize:NSMakeSize(1000, 600)];
    XCTAssertTrue(MPRunLoopUntil(20.0, ^BOOL{
        return [MPPreviewEvaluate(document.preview,
            @"!!document.getElementById('the-end')") boolValue]
            && document.preview.contentHeight > 1000.0;
    }), @"the document should be shown");
    // Opening a document draws it more than once. Wait for the last time.
    XCTAssertTrue(MPRunLoopUntil(20.0, ^BOOL{
        MPPreviewEvaluate(document.preview, @"window.settled = true");
        MPRunLoopUntil(0.5, ^BOOL{ return NO; });
        return [MPPreviewEvaluate(document.preview,
                                  @"window.settled === true") boolValue];
    }), @"the document should stop reloading");
    return document;
}

- (void)testLinkWithinADocumentStaysWhereItJumped
{
    MPPreferences *preferences = [MPPreferences sharedInstance];
    BOOL synced = preferences.editorSyncScrolling;
    for (NSNumber *sync in @[@NO, @YES])
    {
        preferences.editorSyncScrolling = sync.boolValue;
        MPDocument *document = [self documentWithInternalLink];
        MPPreviewView *preview = document.preview;
        MPPreviewEvaluate(preview, @"document.querySelector('a').click(), 1");
        XCTAssertTrue(MPRunLoopUntil(5.0, ^BOOL{
            return preview.scrollTop > 500.0;
        }), @"sync %@: the link should jump", sync);
        MPRunLoopUntil(0.6, ^BOOL{ return NO; });
        XCTAssertGreaterThan(preview.scrollTop, 500.0,
                             @"sync %@: the page should stay there", sync);
        [document close];
    }
    preferences.editorSyncScrolling = synced;
}

- (void)testExportedPDFHasWorkingInternalLinks
{
    MPDocument *document = [self documentWithInternalLink];
    NSURL *url = [self.folder URLByAppendingPathComponent:@"export.pdf"];
    document.pdfExportURL = url;
    [document printDocumentWithSettings:@{
        NSPrintJobDisposition: NSPrintSaveJob, NSPrintJobSavingURL: url,
    } showPrintPanel:NO delegate:nil didPrintSelector:NULL contextInfo:NULL];
    XCTAssertTrue(MPRunLoopUntil(30.0, ^BOOL{
        return document.pdfExportURL == nil;
    }), @"the export should finish");

    PDFDocument *pdf = [[PDFDocument alloc] initWithURL:url];
    XCTAssertGreaterThan(pdf.pageCount, 1u);
    // A destination knows its page only once the page has been read.
    NSMutableArray<PDFPage *> *pages = [NSMutableArray array];
    for (NSUInteger i = 0; i < pdf.pageCount; i++)
        [pages addObject:[pdf pageAtIndex:i]];
    NSUInteger links = 0;
    for (PDFAnnotation *annotation in pages.firstObject.annotations)
    {
        PDFDestination *destination = annotation.destination;
        if ([annotation.action isKindOfClass:[PDFActionGoTo class]])
            destination = ((PDFActionGoTo *)annotation.action).destination;
        if (!destination)
            continue;
        links++;
        XCTAssertEqualObjects(destination.page, pages.lastObject,
                              @"the link should lead to its heading's page");
    }
    XCTAssertEqual(links, 1u, @"one link, with nothing on top of it");
    [document close];
}

@end
