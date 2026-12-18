/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import "FDIRCFormatting.h"

enum {
	FDBold = 0x02,
	FDColor = 0x03,
	FDHexColor = 0x04,
	FDReset = 0x0F,
	FDMonospace = 0x11,
	FDReverse = 0x16,
	FDItalic = 0x1D,
	FDStrikethrough = 0x1E,
	FDUnderline = 0x1F,
};

// The 16 classic colours and the 83 extended ones, as listed by the formatting specification.
static const uint32_t FDPalette[99] = {
	0xffffff, 0x000000, 0x00007f, 0x009300, 0xff0000, 0x7f0000, 0x9c009c, 0xfc7f00,
	0xffff00, 0x00fc00, 0x009393, 0x00ffff, 0x0000fc, 0xff00ff, 0x7f7f7f, 0xd2d2d2,
	0x470000, 0x472100, 0x474700, 0x324700, 0x004700, 0x00472c, 0x004747, 0x002747,
	0x000047, 0x2e0047, 0x470047, 0x47002a, 0x740000, 0x743a00, 0x747400, 0x517400,
	0x007400, 0x007449, 0x007474, 0x004074, 0x000074, 0x4b0074, 0x740074, 0x740045,
	0xb50000, 0xb56300, 0xb5b500, 0x7db500, 0x00b500, 0x00b571, 0x00b5b5, 0x0063b5,
	0x0000b5, 0x7500b5, 0xb500b5, 0xb5006b, 0xff0000, 0xff8c00, 0xffff00, 0xb2ff00,
	0x00ff00, 0x00ffa0, 0x00ffff, 0x008cff, 0x0000ff, 0xa500ff, 0xff00ff, 0xff0098,
	0xff5959, 0xffb459, 0xffff71, 0xcfff60, 0x6fff6f, 0x65ffc9, 0x6dffff, 0x59b4ff,
	0x5959ff, 0xc459ff, 0xff66ff, 0xff59bc, 0xff9c9c, 0xffd39c, 0xffff9c, 0xe2ff9c,
	0x9cff9c, 0x9cffdb, 0x9cffff, 0x9cd3ff, 0x9c9cff, 0xdc9cff, 0xff9cff, 0xff94d3,
	0x000000, 0x131313, 0x282828, 0x363636, 0x4d4d4d, 0x656565, 0x818181, 0x9f9f9f,
	0xbcbcbc, 0xe2e2e2, 0xffffff,
};

static NSColor *FDColorFromRGB(uint32_t rgb)
{
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xff) / 255.0
	                           green:((rgb >> 8) & 0xff) / 255.0
	                            blue:(rgb & 0xff) / 255.0
	                           alpha:1.0];
}

typedef struct {
	BOOL bold, italic, underline, strikethrough, monospace, reverse;
} FDState;

@implementation FDIRCFormatting

+ (nullable NSColor *)colorForIndex:(NSInteger)index
{
	if (index < 0 || index >= 99) return nil;
	return FDColorFromRGB(FDPalette[index]);
}

+ (NSInteger)indexForColor:(NSColor *)color
{
	NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
	if (!rgb) return 1;
	NSInteger best = 1;
	double bestDistance = DBL_MAX;
	for (NSInteger i = 0; i < 16; i++) {
		uint32_t value = FDPalette[i];
		double dr = rgb.redComponent * 255.0 - ((value >> 16) & 0xff);
		double dg = rgb.greenComponent * 255.0 - ((value >> 8) & 0xff);
		double db = rgb.blueComponent * 255.0 - (value & 0xff);
		double distance = dr * dr + dg * dg + db * db;
		if (distance < bestDistance) {
			bestDistance = distance;
			best = i;
		}
	}
	return best;
}

static BOOL FDIsDigit(unichar c) { return c >= '0' && c <= '9'; }
static BOOL FDIsHex(unichar c) { return FDIsDigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }

/// Reads up to two digits at *index; returns -1 when there are none.
static NSInteger FDReadColorNumber(NSString *string, NSUInteger *index)
{
	NSUInteger length = string.length;
	if (*index >= length || !FDIsDigit([string characterAtIndex:*index])) return -1;
	NSInteger value = [string characterAtIndex:(*index)++] - '0';
	if (*index < length && FDIsDigit([string characterAtIndex:*index])) {
		value = value * 10 + ([string characterAtIndex:(*index)++] - '0');
	}
	return value;
}

static NSColor *FDReadHexColor(NSString *string, NSUInteger *index)
{
	NSUInteger length = string.length;
	if (*index + 6 > length) return nil;
	for (NSUInteger i = 0; i < 6; i++) {
		if (!FDIsHex([string characterAtIndex:*index + i])) return nil;
	}
	unsigned int rgb = 0;
	[[NSScanner scannerWithString:[string substringWithRange:NSMakeRange(*index, 6)]] scanHexInt:&rgb];
	*index += 6;
	return FDColorFromRGB(rgb);
}

/// Walks the string once, calling block for every run of plain text with the formatting state in force.
static void FDEnumerateRuns(NSString *string, void (^block)(NSString *text, FDState state, NSColor *foreground, NSColor *background))
{
	__block FDState state = {0};
	__block NSColor *foreground = nil;
	__block NSColor *background = nil;
	NSMutableString *run = [NSMutableString string];
	NSUInteger length = string.length;
	NSUInteger index = 0;

	void (^flush)(void) = ^{
		if (run.length) {
			block([run copy], state, foreground, background);
			[run setString:@""];
		}
	};

	while (index < length) {
		unichar c = [string characterAtIndex:index];
		switch (c) {
			case FDBold: flush(); state.bold = !state.bold; index++; break;
			case FDItalic: flush(); state.italic = !state.italic; index++; break;
			case FDUnderline: flush(); state.underline = !state.underline; index++; break;
			case FDStrikethrough: flush(); state.strikethrough = !state.strikethrough; index++; break;
			case FDMonospace: flush(); state.monospace = !state.monospace; index++; break;
			case FDReverse: flush(); state.reverse = !state.reverse; index++; break;
			case FDReset: flush(); state = (FDState){0}; foreground = nil; background = nil; index++; break;
			case FDColor: {
				flush();
				index++;
				NSInteger fg = FDReadColorNumber(string, &index);
				if (fg < 0) {
					foreground = nil;
					background = nil;
					break;
				}
				foreground = [FDIRCFormatting colorForIndex:fg];
				if (index + 1 < length && [string characterAtIndex:index] == ',' && FDIsDigit([string characterAtIndex:index + 1])) {
					index++;
					background = [FDIRCFormatting colorForIndex:FDReadColorNumber(string, &index)];
				}
				break;
			}
			case FDHexColor: {
				flush();
				index++;
				NSColor *fg = FDReadHexColor(string, &index);
				if (!fg) {
					foreground = nil;
					background = nil;
					break;
				}
				foreground = fg;
				if (index < length && [string characterAtIndex:index] == ',') {
					NSUInteger probe = index + 1;
					NSColor *bg = FDReadHexColor(string, &probe);
					if (bg) {
						background = bg;
						index = probe;
					}
				}
				break;
			}
			default:
				// Other C0 controls carry no text; tab is kept.
				if (c < 0x20 && c != '\t') {
					index++;
				} else {
					[run appendFormat:@"%C", c];
					index++;
				}
				break;
		}
	}
	flush();
}

+ (NSAttributedString *)attributedStringFromIRCString:(NSString *)string baseFont:(NSFont *)baseFont
{
	NSMutableAttributedString *result = [[NSMutableAttributedString alloc] init];
	NSFontManager *fontManager = [NSFontManager sharedFontManager];
	if (!baseFont) baseFont = [NSFont systemFontOfSize:[NSFont systemFontSize]];
	NSFont *monospace = [NSFont userFixedPitchFontOfSize:baseFont.pointSize] ?: baseFont;

	FDEnumerateRuns(string, ^(NSString *text, FDState state, NSColor *runForeground, NSColor *runBackground) {
		NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
		NSFont *font = state.monospace ? monospace : baseFont;
		if (state.bold) font = [fontManager convertFont:font toHaveTrait:NSBoldFontMask];
		if (state.italic) font = [fontManager convertFont:font toHaveTrait:NSItalicFontMask];
		attributes[NSFontAttributeName] = font;
		if (state.underline) attributes[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
		if (state.strikethrough) attributes[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);

		NSColor *foreground = runForeground;
		NSColor *background = runBackground;
		if (state.reverse) {
			NSColor *swap = foreground ?: [NSColor blackColor];
			foreground = background ?: [NSColor whiteColor];
			background = swap;
		}
		if (foreground) attributes[NSForegroundColorAttributeName] = foreground;
		if (background) attributes[NSBackgroundColorAttributeName] = background;

		[result appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attributes]];
	});
	return result;
}

+ (NSString *)strippedString:(NSString *)string
{
	NSMutableString *result = [NSMutableString stringWithCapacity:string.length];
	FDEnumerateRuns(string, ^(NSString *text, FDState state, NSColor *foreground, NSColor *background) {
		[result appendString:text];
	});
	return result;
}

static BOOL FDIsDefaultTextColor(NSColor *color)
{
	if (!color) return YES;
	NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
	if (!rgb) return YES;
	CGFloat r = rgb.redComponent, g = rgb.greenComponent, b = rgb.blueComponent;
	BOOL black = (r < 0.05 && g < 0.05 && b < 0.05);
	BOOL white = (r > 0.95 && g > 0.95 && b > 0.95);
	return black || white;
}

+ (NSString *)IRCStringFromAttributedString:(NSAttributedString *)attributedString
{
	NSMutableString *result = [NSMutableString string];
	NSFontManager *fontManager = [NSFontManager sharedFontManager];
	__block BOOL bold = NO, italic = NO, underline = NO, strikethrough = NO;
	__block NSInteger color = -1;

	[attributedString enumerateAttributesInRange:NSMakeRange(0, attributedString.length)
	                                     options:0
	                                  usingBlock:^(NSDictionary *attributes, NSRange range, BOOL *stop) {
		NSFont *font = attributes[NSFontAttributeName];
		NSFontTraitMask traits = font ? [fontManager traitsOfFont:font] : 0;
		BOOL wantBold = (traits & NSBoldFontMask) != 0;
		BOOL wantItalic = (traits & NSItalicFontMask) != 0;
		BOOL wantUnderline = [attributes[NSUnderlineStyleAttributeName] integerValue] != 0;
		BOOL wantStrikethrough = [attributes[NSStrikethroughStyleAttributeName] integerValue] != 0;
		NSColor *foreground = attributes[NSForegroundColorAttributeName];
		NSInteger wantColor = FDIsDefaultTextColor(foreground) ? -1 : [FDIRCFormatting indexForColor:foreground];

		if (wantBold != bold) { [result appendFormat:@"%C", (unichar)FDBold]; bold = wantBold; }
		if (wantItalic != italic) { [result appendFormat:@"%C", (unichar)FDItalic]; italic = wantItalic; }
		if (wantUnderline != underline) { [result appendFormat:@"%C", (unichar)FDUnderline]; underline = wantUnderline; }
		if (wantStrikethrough != strikethrough) { [result appendFormat:@"%C", (unichar)FDStrikethrough]; strikethrough = wantStrikethrough; }

		NSString *text = [attributedString.string substringWithRange:range];
		if (wantColor != color) {
			if (wantColor < 0) {
				[result appendFormat:@"%C", (unichar)FDColor];
			} else {
				// Always two digits, so text that starts with a digit is not read as part of the colour.
				[result appendFormat:@"%C%02ld", (unichar)FDColor, (long)wantColor];
			}
			color = wantColor;
		}
		[result appendString:text];
	}];
	if (bold || italic || underline || strikethrough || color >= 0) {
		[result appendFormat:@"%C", (unichar)FDReset];
	}
	return result;
}

@end
