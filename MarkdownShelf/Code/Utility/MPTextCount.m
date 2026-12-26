//
//  MPTextCount.m
//  Markdown Shelf
//
//  Created by Tzu-ping Chung on 18/1.
//  Copyright (c) 2015 Tzu-ping Chung . All rights reserved.
//

#import "MPTextCount.h"

MPTextCount MPTextCountForString(NSString *string)
{
    if (!string.length)
        return (MPTextCount){0, 0, 0};

    __block NSUInteger words = 0;
    NSStringEnumerationOptions options =
        NSStringEnumerationByWords | NSStringEnumerationSubstringNotRequired;
    [string enumerateSubstringsInRange:NSMakeRange(0, string.length)
                               options:options
                            usingBlock:^(__unused NSString *substring,
                                         __unused NSRange substringRange,
                                         __unused NSRange enclosingRange,
                                         __unused BOOL *stop) {
        words++;
    }];

    static NSCharacterSet *newlineSet = nil;
    static NSCharacterSet *whitespaceAndNewlineSet = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        newlineSet = [NSCharacterSet newlineCharacterSet];
        whitespaceAndNewlineSet = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    });

    NSUInteger characters = 0;
    NSUInteger charactersWithoutSpaces = 0;
    for (NSUInteger i = 0; i < string.length; i++)
    {
        unichar character = [string characterAtIndex:i];
        if (![newlineSet characterIsMember:character])
            characters++;
        if (![whitespaceAndNewlineSet characterIsMember:character])
            charactersWithoutSpaces++;
    }

    return (MPTextCount){words, characters, charactersWithoutSpaces};
}

MPTextCount MPTextCountForPreviewText(NSArray *text)
{
    MPTextCount total = {0, 0, 0};
    for (id piece in text)
    {
        MPTextCount count = {0, 0, 0};
        if ([piece isKindOfClass:[NSArray class]])
        {
            count = MPTextCountForPreviewText(piece);
            count.words = count.words ? 1 : 0;
        }
        else if ([piece isKindOfClass:[NSString class]])
        {
            count = MPTextCountForString(piece);
        }
        total.words += count.words;
        total.characters += count.characters;
        total.charactersWithoutSpaces += count.charactersWithoutSpaces;
    }
    return total;
}
