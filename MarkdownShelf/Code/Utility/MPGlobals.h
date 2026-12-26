//
//  MPGlobals.h
//  Markdown Shelf
//
//  Created by Tzu-ping Chung on 02/12.
//  Copyright (c) 2014 Tzu-ping Chung . All rights reserved.
//

#import "version.h"

// These should match the main bundle's values.
static NSString * const kMPApplicationName = @"Markdown Shelf";

#ifdef DEBUG
static NSString * const kMPApplicationBundleIdentifier = @"org.markdownshelf.app-debug";
#elif MP_APP_STORE
static NSString * const kMPApplicationBundleIdentifier = @"org.markdownshelf.mac";
#else
static NSString * const kMPApplicationBundleIdentifier = @"org.markdownshelf.app";
#endif

#if MP_APP_STORE
static NSString * const kMPApplicationSuiteName = @"org.markdownshelf.mac";
#else
static NSString * const kMPApplicationSuiteName = @"org.markdownshelf.app";
#endif

/** The public repository, or empty until there is one. */
static NSString * const kMPProjectURL = @"https://github.com/tobyglenn/markdown-shelf";
static NSString * const kMPPrivacyURL = @"https://github.com/tobyglenn/markdown-shelf/blob/main/PRIVACY.md";

static NSString * const MPCommandInstallationPath = @"/usr/local/bin/mdshelf";
static NSString * const kMPCommandName = @"mdshelf";

static NSString * const kMPHelpKey = @"help";
static NSString * const kMPVersionKey = @"version";

static NSString * const kMPFilesToOpenKey = @"filesToOpenOnNextLaunch";
static NSString * const kMPPipedContentFileToOpen = @"pipedContentFileToOpenOnNextLaunch";
static NSString * const kMPFoldersToOpenKey = @"foldersToOpenOnNextLaunch";
