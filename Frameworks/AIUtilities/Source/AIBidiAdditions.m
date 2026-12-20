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

#import "AIBidiAdditions.h"

// Blocks whose letters have bidi class R or AL.
static BOOL inRightToLeftBlock(UTF32Char c)
{
	return (c >= 0x0590 && c <= 0x08FF)    // Hebrew, Arabic, Syriac, Arabic Supplement, Thaana, NKo,
	                                       // Samaritan, Mandaic, Syriac Supplement, Arabic Extended-B/A
		|| (c >= 0xFB1D && c <= 0xFDFF)    // Hebrew and Arabic presentation forms A
		|| (c >= 0xFE70 && c <= 0xFEFF)    // Arabic presentation forms B
		|| (c >= 0x10800 && c <= 0x10FFF)  // Cypriot through Old Uyghur, Hanifi Rohingya, Yezidi
		|| (c >= 0x1E800 && c <= 0x1EFFF); // Mende Kikakui, Adlam, Arabic mathematical symbols
}

static NSCharacterSet *strongLetters(void)
{
	static NSCharacterSet *letters = nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSMutableCharacterSet *set = [[NSCharacterSet letterCharacterSet] mutableCopy];
		// letterCharacterSet includes combining marks (category M), which are bidi NSM, not strong.
		[set formIntersectionWithCharacterSet:[[NSCharacterSet nonBaseCharacterSet] invertedSet]];
		letters = [set copy];
		[set release];
	});
	return letters;
}

BOOL AIIsStrongRightToLeftCharacter(UTF32Char c)
{
	switch (c) {
		case 0x200F: // RIGHT-TO-LEFT MARK
		case 0x061C: // ARABIC LETTER MARK
		case 0x061B: // ARABIC SEMICOLON
		case 0x061E: // ARABIC TRIPLE DOT PUNCTUATION MARK
		case 0x061F: // ARABIC QUESTION MARK
		case 0x06D4: // ARABIC FULL STOP
		case 0x05BE: // HEBREW PUNCTUATION MAQAF
		case 0x05C0: // HEBREW PUNCTUATION PASEQ
		case 0x05C3: // HEBREW PUNCTUATION SOF PASUQ
		case 0x05C6: // HEBREW PUNCTUATION NUN HAFUKHA
			return YES;
		default:
			break;
	}
	return inRightToLeftBlock(c) && [strongLetters() longCharacterIsMember:c];
}

static BOOL isStrongLeftToRight(UTF32Char c)
{
	if (c == 0x200E) return YES; // LEFT-TO-RIGHT MARK
	return !inRightToLeftBlock(c) && [strongLetters() longCharacterIsMember:c];
}

@implementation NSString (AIBidiAdditions)

- (NSWritingDirection)baseWritingDirection
{
	CFStringRef string = (CFStringRef)self;
	CFIndex length = CFStringGetLength(string);
	CFStringInlineBuffer buffer;
	CFStringInitInlineBuffer(string, &buffer, CFRangeMake(0, length));

	NSUInteger isolateDepth = 0;
	for (CFIndex i = 0; i < length; i++) {
		UniChar unit = CFStringGetCharacterFromInlineBuffer(&buffer, i);
		UTF32Char c = unit;
		if (CFStringIsSurrogateHighCharacter(unit) && i + 1 < length) {
			UniChar low = CFStringGetCharacterFromInlineBuffer(&buffer, i + 1);
			if (CFStringIsSurrogateLowCharacter(low)) {
				c = CFStringGetLongCharacterForSurrogatePair(unit, low);
				i++;
			}
		}

		if (c == '\n' || c == '\r' || c == 0x2029) {
			// Only the first paragraph decides; past it, nothing strong was found.
			break;
		}
		if (c >= 0x2066 && c <= 0x2068) { // LRI, RLI, FSI
			isolateDepth++;
			continue;
		}
		if (c == 0x2069) { // PDI
			if (isolateDepth > 0) isolateDepth--;
			continue;
		}
		if (isolateDepth > 0) continue;

		if (AIIsStrongRightToLeftCharacter(c)) return NSWritingDirectionRightToLeft;
		if (isStrongLeftToRight(c)) return NSWritingDirectionLeftToRight;
	}
	return NSWritingDirectionNatural;
}

@end
