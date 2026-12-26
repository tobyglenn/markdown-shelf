# Quick Look Extension - Xcode Project Setup

This document describes the Xcode project changes needed to build the Quick Look extension for Markdown Shelf (Issue #284).

## New Targets to Create

### 1. MarkdownShelfCore Framework

Create a new **macOS Framework** target named `MarkdownShelfCore`.

**Bundle Identifier:** `org.markdownshelf.app.Core`

**Source Files to Include:**
- `MarkdownShelfCore/MarkdownShelfCore.h`
- `MarkdownShelfCore/MPQuickLookRenderer.h`
- `MarkdownShelfCore/MPQuickLookRenderer.m`
- `MarkdownShelfCore/MPQuickLookPreferences.h`
- `MarkdownShelfCore/MPQuickLookPreferences.m`

**Dependencies:**
- hoedown (via CocoaPods)
- handlebars-objc (via CocoaPods)

**Build Settings:**
- `MACOSX_DEPLOYMENT_TARGET`: 11.0
- `DEFINES_MODULE`: YES
- `PRODUCT_NAME`: MarkdownShelfCore
- `INFOPLIST_FILE`: Create a basic framework Info.plist

**Public Headers:**
- `MarkdownShelfCore.h`
- `MPQuickLookRenderer.h`
- `MPQuickLookPreferences.h`

### 2. MarkdownShelfQuickLook Extension

Create a new **macOS Quick Look Preview Extension** target named `MarkdownShelfQuickLook`.

**Bundle Identifier:** `org.markdownshelf.app.QuickLook`

**Source Files:**
- `MarkdownShelfQuickLook/PreviewViewController.h`
- `MarkdownShelfQuickLook/PreviewViewController.m`
- `MarkdownShelfQuickLook/Info.plist`

**Dependencies:**
- MarkdownShelfCore.framework (link to the framework)
- WebKit.framework
- Quartz.framework

**Build Settings:**
- `MACOSX_DEPLOYMENT_TARGET`: 11.0
- `CODE_SIGN_ENTITLEMENTS`: `MarkdownShelfQuickLook/MarkdownShelfQuickLook.entitlements`
- `INFOPLIST_FILE`: `MarkdownShelfQuickLook/Info.plist`
- `PRODUCT_BUNDLE_IDENTIFIER`: `org.markdownshelf.app.QuickLook`
- `LD_RUNPATH_SEARCH_PATHS`: `@executable_path/../Frameworks @executable_path/../../../../Frameworks`

**Embed Framework:**
The MarkdownShelfCore.framework should be embedded in the extension.

### 3. Update MarkdownShelfTests Target

Add the following header search paths to MarkdownShelfTests:
- `$(SRCROOT)/MarkdownShelfCore`

This allows tests to import the Quick Look renderer and preferences classes.

## Resource Files

The MarkdownShelfCore framework needs access to these resources:

1. **Styles/** - CSS stylesheets for markdown rendering
2. **Prism/** - Syntax highlighting components
   - `Prism/components/` - Language-specific JS files
   - `Prism/themes/` - Theme CSS files

These can either be:
- Copied into the framework bundle
- Or accessed from the main app bundle via bundle path resolution

## Embedding the Extension

The Quick Look extension must be embedded in the main Markdown Shelf application:

1. In the main Markdown Shelf target, add MarkdownShelfQuickLook to **Embed App Extensions**
2. Ensure the extension is signed with the same team as the main app

## CocoaPods Setup

After updating the Podfile, run:

```bash
bundle exec pod install
```

This will set up the dependencies for the new targets.

## Testing

The test files have been added to the MarkdownShelfTests target:
- `MPQuickLookRendererTests.m` - 37 tests for renderer functionality
- `MPQuickLookPreferencesTests.m` - 19 tests for preferences integration
- `MPPreviewViewControllerTests.m` - Tests for the Quick Look preview controller

Tests are enabled via the `ENABLE_QUICKLOOK_TESTS` build setting, which is already configured in the Xcode project:
- Debug configuration: `GCC_PREPROCESSOR_DEFINITIONS = ENABLE_QUICKLOOK_TESTS=1`
- Release configuration: `GCC_PREPROCESSOR_DEFINITIONS = ENABLE_QUICKLOOK_TESTS=1`

**Running Tests:**

Run Quick Look tests using Xcode (Cmd+U) or from command line:
```bash
xcodebuild test -workspace Markdown Shelf\ 3000.xcworkspace \
  -scheme MarkdownShelfTests \
  -configuration Debug
```

## Verification

After setup, verify:

1. MarkdownShelfCore framework builds successfully
2. MarkdownShelfQuickLook extension builds and links to MarkdownShelfCore
3. Markdown Shelf app builds and embeds both the framework and extension
4. Tests compile and run successfully with all 55+ Quick Look tests passing
