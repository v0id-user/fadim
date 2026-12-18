/*
 * Fadim is the legal property of its developers, whose names are listed in the copyright file included
 * with this source distribution.
 *
 * This program is free software; you can redistribute it and/or modify it under the terms of the GNU
 * General Public License as published by the Free Software Foundation; either version 2 of the License,
 * or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
 * the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
 * Public License for more details.
 */

#import <Foundation/Foundation.h>
#import <AppKit/NSText.h>

/*!
 * Base writing direction of a paragraph, decided the way the Unicode
 * Bidirectional Algorithm does it (UAX #9, rules P2 and P3): the first
 * character with a strong direction wins. Text in isolates (U+2066..U+2069)
 * is skipped, as P2 requires.
 *
 * Replaces the FriBidi framework Adium linked for this one question.
 */
@interface NSString (AIBidiAdditions)

/*!
 * NSWritingDirectionLeftToRight or NSWritingDirectionRightToLeft for the
 * first strong character, or NSWritingDirectionNatural when the string has
 * none (digits, punctuation, emoji and spaces only).
 */
- (NSWritingDirection)baseWritingDirection;

@end

/*! YES for characters of bidi class R or AL (Hebrew, Arabic, Syriac, Thaana, NKo and their kin). */
BOOL AIIsStrongRightToLeftCharacter(UTF32Char c);
