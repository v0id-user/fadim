#import "FDTest.h"
#import "FDIRCFormatting.h"

static NSFont *BaseFont(void)
{
	return [NSFont fontWithName:@"Helvetica" size:12];
}

FD_TEST(stripsAllFormatting)
{
	NSString *input = @"\002bold\002 \00304,01red\003 \035it\035 \037u\037 \036s\036 \021m\021 \026r\026 \0040000ffhex\017 end";
	FDExpectEqualObjects([FDIRCFormatting strippedString:input], @"bold red it u s m r hex end");
}

FD_TEST(colourDigitsAfterCodeAreNotEaten)
{
	// At most two digits belong to a colour code; the rest is text.
	FDExpectEqualObjects([FDIRCFormatting strippedString:@"\003" @"0123"], @"23");
	FDExpectEqualObjects([FDIRCFormatting strippedString:@"\003" @"4,5x"], @"x");
	FDExpectEqualObjects([FDIRCFormatting strippedString:@"\003" @"4,x"], @",x");
	// Colour codes are written in ASCII digits; Arabic ones are text.
	FDExpectEqualObjects([FDIRCFormatting strippedString:@"\003" @"4٣ نجوم"], @"٣ نجوم");
}

FD_TEST(decodesBoldAndColourAttributes)
{
	NSAttributedString *result = [FDIRCFormatting attributedStringFromIRCString:@"a \002b\002 \00304c" baseFont:BaseFont()];
	FDExpectEqualObjects(result.string, @"a b c");
	NSFont *boldFont = [result attribute:NSFontAttributeName atIndex:2 effectiveRange:NULL];
	FDExpect(([[NSFontManager sharedFontManager] traitsOfFont:boldFont] & NSBoldFontMask) != 0);
	NSFont *plainFont = [result attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
	FDExpect(([[NSFontManager sharedFontManager] traitsOfFont:plainFont] & NSBoldFontMask) == 0);
	NSColor *red = [[result attribute:NSForegroundColorAttributeName atIndex:4 effectiveRange:NULL] colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
	FDExpect(red.redComponent > 0.99 && red.greenComponent < 0.01);
	FDExpect([result attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] == nil);
}

FD_TEST(resetClearsEverything)
{
	NSAttributedString *result = [FDIRCFormatting attributedStringFromIRCString:@"\002\037\00303x\017y" baseFont:BaseFont()];
	FDExpect([result attribute:NSForegroundColorAttributeName atIndex:1 effectiveRange:NULL] == nil);
	FDExpect([result attribute:NSUnderlineStyleAttributeName atIndex:1 effectiveRange:NULL] == nil);
	NSFont *font = [result attribute:NSFontAttributeName atIndex:1 effectiveRange:NULL];
	FDExpect(([[NSFontManager sharedFontManager] traitsOfFont:font] & NSBoldFontMask) == 0);
}

FD_TEST(encodesBoldAndColour)
{
	NSFontManager *manager = [NSFontManager sharedFontManager];
	NSMutableAttributedString *input = [[NSMutableAttributedString alloc] initWithString:@"plain bold red"
	                                                                           attributes:@{NSFontAttributeName: BaseFont()}];
	[input addAttribute:NSFontAttributeName value:[manager convertFont:BaseFont() toHaveTrait:NSBoldFontMask] range:NSMakeRange(6, 4)];
	[input addAttribute:NSForegroundColorAttributeName value:[NSColor colorWithSRGBRed:1 green:0 blue:0 alpha:1] range:NSMakeRange(11, 3)];
	NSString *encoded = [FDIRCFormatting IRCStringFromAttributedString:input];
	FDExpectEqualObjects(encoded, @"plain \002bold\002 \00304red\017");
}

FD_TEST(defaultTextColourIsNotSent)
{
	NSAttributedString *input = [[NSAttributedString alloc] initWithString:@"hello"
	                                                            attributes:@{NSForegroundColorAttributeName: [NSColor blackColor],
	                                                                         NSFontAttributeName: BaseFont()}];
	FDExpectEqualObjects([FDIRCFormatting IRCStringFromAttributedString:input], @"hello");
}
