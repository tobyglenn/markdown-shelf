//
//  MPTextCount.h
//  Markdown Shelf
//
//  Created by Tzu-ping Chung on 18/1.
//  Copyright (c) 2015 Tzu-ping Chung . All rights reserved.
//

#import <Foundation/Foundation.h>

typedef struct
{
    NSUInteger words;
    NSUInteger characters;
    NSUInteger charactersWithoutSpaces;
} MPTextCount;

/// Issue #452: Counts an arbitrary string the way the document-wide count
/// treats each piece of the preview's text. Used for the editor's selection.
FOUNDATION_EXPORT MPTextCount MPTextCountForString(NSString *string);

/// Counts the preview's text, as -[MPPreviewView getTextWithCompletion:] gives
/// it. An inline code element counts as one word, however many it holds.
FOUNDATION_EXPORT MPTextCount MPTextCountForPreviewText(NSArray *text);
