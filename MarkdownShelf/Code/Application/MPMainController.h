//
//  MPMainController.h
//  Markdown Shelf
//
//  Created by Tzu-ping Chung  on 7/06/2014.
//  Copyright (c) 2014 Tzu-ping Chung . All rights reserved.
//

#import <Foundation/Foundation.h>
@class MPPreferences;
#if !MP_APP_STORE
@class SPUStandardUpdaterController;
#endif

@interface MPMainController : NSObject <NSApplicationDelegate, NSMenuItemValidation>

@property (nonatomic, readonly) MPPreferences *preferences;

#if !MP_APP_STORE
/** The Sparkle updater controller. Created at init (not started); started in
    applicationDidFinishLaunching: unless the updater is disabled for this
    process (XCTest loaded, or -MPDisableUpdater YES launch argument). */
@property (nonatomic, readonly, strong) SPUStandardUpdaterController *updaterController;
#endif

/** Forwards to the updater controller; target of the
    "Check for Updates…" main-menu item. */
- (IBAction)checkForUpdates:(id)sender;

/** Prompts for a directory and opens it as a folder workspace; target of the
    "Open Folder…" main-menu item. */
- (IBAction)openFolder:(id)sender;

/** Opens the window that loads Markdown from a GitHub address. */
- (IBAction)openFromGitHub:(id)sender;

/** Opens the window that pairs phones. */
- (IBAction)readOnPhone:(id)sender;

@end
