#import <Cocoa/Cocoa.h>

/// Keeps more recent documents than the system default, because the Open Recent
/// menu is also the list a paired phone sees.
@interface MPDocumentController : NSDocumentController
@end
