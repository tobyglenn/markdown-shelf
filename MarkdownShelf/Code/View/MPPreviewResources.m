//
//  MPPreviewResources.m
//  Markdown Shelf
//

#import "MPPreviewResources.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString * const kMPPreviewScheme = @"markdownshelf-file";
static NSString * const kMPPreviewFileHost = @"local";
static NSString * const kMPPreviewUnsavedHost = @"unsaved";
static NSString * const kMPPreviewMathJaxHost = @"mathjax";

NS_INLINE NSString *MPReplaceMatches(NSRegularExpression *regex,
                                     NSString *string,
                                     NSString *(^replace)(NSString *match))
{
    NSMutableString *result = nil;
    NSUInteger copied = 0;
    for (NSTextCheckingResult *match in
         [regex matchesInString:string options:0
                          range:NSMakeRange(0, string.length)])
    {
        if (!result)
            result = [NSMutableString stringWithCapacity:string.length + 256];
        [result appendString:[string substringWithRange:NSMakeRange(
            copied, match.range.location - copied)]];
        [result appendString:replace([string substringWithRange:match.range])];
        copied = NSMaxRange(match.range);
    }
    if (!result)
        return string;
    [result appendString:[string substringFromIndex:copied]];
    return result;
}

NS_INLINE NSRegularExpression *MPRegex(NSString *pattern)
{
    return [NSRegularExpression regularExpressionWithPattern:pattern
        options:NSRegularExpressionCaseInsensitive
                | NSRegularExpressionDotMatchesLineSeparators error:NULL];
}

// Writes the file: URLs in an attribute's value or a style sheet with the
// preview's scheme. The lookbehind keeps it to the start of a URL.
NS_INLINE NSString *MPReplaceFileURLs(NSString *string)
{
    static NSRegularExpression *regex = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        regex = MPRegex(@"(?<![\\w.+-])file:(?://(?:localhost)?)?(?=/)");
    });
    NSString *prefix = [NSString stringWithFormat:@"%@://%@",
                        kMPPreviewScheme, kMPPreviewFileHost];
    return MPReplaceMatches(regex, string, ^(NSString *match) {
        return prefix;
    });
}


@interface MPPreviewResources ()
@property (strong) NSHashTable<id<WKURLSchemeTask>> *tasks;
@end


@implementation MPPreviewResources

+ (NSString *)scheme
{
    return kMPPreviewScheme;
}

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _tasks = [NSHashTable hashTableWithOptions:
              NSPointerFunctionsStrongMemory
              | NSPointerFunctionsObjectPointerPersonality];
    return self;
}

+ (NSURL *)previewURLForURL:(NSURL *)url
{
    if (!url)
        return [NSURL URLWithString:[NSString stringWithFormat:@"%@://%@/",
                kMPPreviewScheme, kMPPreviewUnsavedHost]];
    if (!url.isFileURL)
        return url;
    return [NSURL URLWithString:MPReplaceFileURLs(url.absoluteString)] ?: url;
}

+ (NSURL *)URLForPreviewURL:(NSURL *)url
{
    if (!url || [url.scheme caseInsensitiveCompare:kMPPreviewScheme]
                != NSOrderedSame)
        return url;
    if (![url.host isEqualToString:kMPPreviewFileHost])
        return nil;
    NSString *prefix = [NSString stringWithFormat:@"%@://%@",
                        kMPPreviewScheme, kMPPreviewFileHost];
    return [NSURL URLWithString:[@"file://" stringByAppendingString:
            [url.absoluteString substringFromIndex:prefix.length]]];
}

+ (NSString *)previewHTMLForHTML:(NSString *)html
{
    static NSRegularExpression *policy, *tag, *attribute, *style, *mathJax;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        policy = MPRegex(@"<meta http-equiv=\"Content-Security-Policy\"[^>]*>");
        tag = MPRegex(@"<[a-z](?:[^>\"']++|\"[^\"]*+\"|'[^']*+')*+>");
        attribute = MPRegex(@"\\b(?:src|href|srcset|poster|style|background)"
                             "\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>\"']+)");
        style = MPRegex(@"<style\\b[^>]*>.*?</style>");
        mathJax = MPRegex(@"https?://(?=[^\"'\\s?#]*/MathJax\\.js\\b)");
    });

    // The renderer writes the policy, before anything from the document.
    NSTextCheckingResult *first =
        [policy firstMatchInString:html options:0
                             range:NSMakeRange(0, html.length)];
    if (first)
    {
        NSString *own = [[html substringWithRange:first.range]
            stringByReplacingOccurrencesOfString:@" file:"
            withString:[NSString stringWithFormat:@" %@:", kMPPreviewScheme]];
        html = [html stringByReplacingCharactersInRange:first.range
                                             withString:own];
    }

    // MathJax comes from the app, with a fix, and finds the rest of itself
    // where the page says it is. See -dataForURL:type:.
    NSString *mathJaxPrefix = [NSString stringWithFormat:@"%@://%@/",
                               kMPPreviewScheme, kMPPreviewMathJaxHost];
    html = MPReplaceMatches(tag, html, ^(NSString *element) {
        return MPReplaceMatches(attribute, element, ^(NSString *value) {
            value = MPReplaceFileURLs(value);
            if ([element.lowercaseString hasPrefix:@"<script"])
                value = MPReplaceMatches(mathJax, value, ^(NSString *match) {
                    return mathJaxPrefix;
                });
            return value;
        });
    });
    return MPReplaceMatches(style, html, ^(NSString *sheet) {
        return MPReplaceFileURLs(sheet);
    });
}


#pragma mark - WKURLSchemeHandler

- (NSData *)dataForURL:(NSURL *)url type:(NSString **)type
{
    if ([url.host isEqualToString:kMPPreviewMathJaxHost])
    {
        // MathJax takes the place it was loaded from as its root. The rest of
        // it is on the server that the page named, so say so.
        NSURL *own = [[NSBundle mainBundle] URLForResource:@"MathJax"
                                             withExtension:@"js"
                                              subdirectory:@"MathJax"];
        NSData *source = own ? [NSData dataWithContentsOfURL:own] : nil;
        if (!source)
            return nil;
        NSString *root = [@"https:/" stringByAppendingString:
                          url.path.stringByDeletingLastPathComponent];
        NSData *config = [NSJSONSerialization
            dataWithJSONObject:@{@"root": root} options:0 error:NULL];
        NSMutableData *data = [[@"window.MathJax="
            dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [data appendData:config];
        [data appendData:[@";\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [data appendData:source];
        *type = @"text/javascript";
        return data;
    }

    NSURL *file = [[self class] URLForPreviewURL:url];
    NSNumber *regular = nil;
    [file.URLByResolvingSymlinksInPath getResourceValue:&regular
        forKey:NSURLIsRegularFileKey error:NULL];
    if (!file.isFileURL || !regular.boolValue)
        return nil;
    NSData *data = [NSData dataWithContentsOfFile:file.path
        options:NSDataReadingMappedIfSafe error:NULL];

    NSString *extension = file.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"css"])
    {
        *type = @"text/css";
        NSString *sheet = data ? [[NSString alloc]
            initWithData:data encoding:NSUTF8StringEncoding] : nil;
        return sheet ? [MPReplaceFileURLs(sheet)
                        dataUsingEncoding:NSUTF8StringEncoding] : data;
    }
    if ([extension isEqualToString:@"js"])
        *type = @"text/javascript";
    else if (@available(macOS 11.0, *))
        *type = [UTType typeWithFilenameExtension:extension]
            .preferredMIMEType ?: @"application/octet-stream";
    return data;
}

// The part of the data that a Range header asks for, which media players use.
// Returns NO if the request wants all of it.
- (BOOL)range:(NSRange *)range forRequest:(NSURLRequest *)request
       length:(NSUInteger)length
{
    NSString *header = [request valueForHTTPHeaderField:@"Range"];
    if (![header hasPrefix:@"bytes="] || [header containsString:@","]
            || !length)
        return NO;
    NSArray<NSString *> *ends =
        [[header substringFromIndex:6] componentsSeparatedByString:@"-"];
    if (ends.count != 2 || !(ends[0].length + ends[1].length))
        return NO;
    long long start = ends[0].longLongValue;
    long long end = ends[1].length ? ends[1].longLongValue
                                   : (long long)length - 1;
    if (!ends[0].length)
    {
        start = MAX(0, (long long)length - end);
        end = (long long)length - 1;
    }
    end = MIN(end, (long long)length - 1);
    if (start < 0 || start > end)
        return NO;
    *range = NSMakeRange((NSUInteger)start, (NSUInteger)(end - start + 1));
    return YES;
}

- (void)webView:(WKWebView *)webView
        startURLSchemeTask:(id<WKURLSchemeTask>)task
{
    NSURLRequest *request = task.request;
    NSURL *url = request.URL;
    BOOL allowed = !self.allowsURL || self.allowsURL(url);
    [self.tasks addObject:task];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *type = nil;
        NSData *data = allowed ? [self dataForURL:url type:&type] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            // WebKit raises an exception for a task that it has stopped.
            if (![self.tasks containsObject:task])
                return;
            [self.tasks removeObject:task];
            if (!data)
            {
                [task didFailWithError:[NSError
                    errorWithDomain:NSURLErrorDomain
                               code:NSURLErrorFileDoesNotExist userInfo:nil]];
                return;
            }
            NSData *body = data;
            NSInteger status = 200;
            NSMutableDictionary *headers = [@{
                @"Content-Type": type ?: @"application/octet-stream",
                @"Cache-Control": @"no-store",
                @"Accept-Ranges": @"bytes",
            } mutableCopy];
            NSRange range;
            if ([self range:&range forRequest:request length:data.length])
            {
                status = 206;
                body = [data subdataWithRange:range];
                headers[@"Content-Range"] = [NSString stringWithFormat:
                    @"bytes %lu-%lu/%lu", (unsigned long)range.location,
                    (unsigned long)NSMaxRange(range) - 1,
                    (unsigned long)data.length];
            }
            headers[@"Content-Length"] =
                [NSString stringWithFormat:@"%lu", (unsigned long)body.length];
            [task didReceiveResponse:[[NSHTTPURLResponse alloc]
                initWithURL:url statusCode:status HTTPVersion:@"HTTP/1.1"
               headerFields:headers]];
            [task didReceiveData:body];
            [task didFinish];
        });
    });
}

- (void)webView:(WKWebView *)webView
        stopURLSchemeTask:(id<WKURLSchemeTask>)task
{
    [self.tasks removeObject:task];
}

@end
