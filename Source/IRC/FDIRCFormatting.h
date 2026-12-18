/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/*!
 * IRC text formatting (bold, italics, underline, strikethrough, monospace, reverse and colours) to and
 * from attributed strings, following https://modern.ircdocs.horse/formatting.html.
 */
@interface FDIRCFormatting : NSObject

/// Decode an IRC message body. Control codes become attributes; unknown control characters are dropped.
/// Without a base font, runs use the system font.
+ (NSAttributedString *)attributedStringFromIRCString:(NSString *)string baseFont:(nullable NSFont *)baseFont;

/// The text with every formatting code removed.
+ (NSString *)strippedString:(NSString *)string;

/// Encode an attributed string for sending. Colours are only sent when they differ from the default text
/// colour, so ordinary typing never paints other people's screens black.
+ (NSString *)IRCStringFromAttributedString:(NSAttributedString *)attributedString;

/// The colour for an index of the 99-colour palette, or nil for 99 (the default colour) and out-of-range values.
+ (nullable NSColor *)colorForIndex:(NSInteger)index;

/// The closest palette index (0-15) for a colour.
+ (NSInteger)indexForColor:(NSColor *)color;

@end

NS_ASSUME_NONNULL_END
