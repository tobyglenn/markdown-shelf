//
//  MPPreviewResources.h
//  Markdown Shelf
//
//  Gives the preview the files a document refers to.
//

#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

/// WebKit draws pages in another process, which may not read the user's files.
/// The preview's file: URLs are therefore written with a scheme of our own,
/// and this handler reads the files in the app, which has access to them.
///
/// The page's Content Security Policy lets it show these files as images,
/// media, styles and scripts. It does not let a script read them.
@interface MPPreviewResources : NSObject <WKURLSchemeHandler>

/// The scheme that stands in for file:.
@property (class, readonly) NSString *scheme;

/// Returns NO to refuse a resource. Used by tests.
@property (copy, nullable) BOOL (^allowsURL)(NSURL *url);

/// The address the preview uses for a file. Other URLs are returned as they
/// are. Nil, for a document that is not saved, gives an address with no files.
+ (NSURL *)previewURLForURL:(nullable NSURL *)url;

/// The reverse of previewURLForURL:. Returns nil for an address that stands
/// for no file.
+ (nullable NSURL *)URLForPreviewURL:(nullable NSURL *)url;

/// Rewrites the file: URLs in a rendered page, and in its security policy.
+ (NSString *)previewHTMLForHTML:(NSString *)html;

@end

NS_ASSUME_NONNULL_END
