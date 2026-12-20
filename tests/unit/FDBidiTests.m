#import "FDTest.h"
#import "AIBidiAdditions.h"

FD_TEST(baseDirectionFollowsFirstStrongCharacter)
{
	FDExpectEqual([@"مرحبا hello" baseWritingDirection], NSWritingDirectionRightToLeft);
	FDExpectEqual([@"hello مرحبا" baseWritingDirection], NSWritingDirectionLeftToRight);
	FDExpectEqual([@"123 :) مرحبا" baseWritingDirection], NSWritingDirectionRightToLeft);
	FDExpectEqual([@"שלום" baseWritingDirection], NSWritingDirectionRightToLeft);
	FDExpectEqual([@"12345 !?" baseWritingDirection], NSWritingDirectionNatural);
}

FD_TEST(isolatedTextIsSkipped)
{
	// U+2067 RIGHT-TO-LEFT ISOLATE ... U+2069 POP DIRECTIONAL ISOLATE: content inside does not count.
	FDExpectEqual([@"\u2067مرحبا\u2069 hello" baseWritingDirection], NSWritingDirectionLeftToRight);
}

FD_TEST(onlyTheFirstParagraphCounts)
{
	FDExpectEqual([@"123\nمرحبا" baseWritingDirection], NSWritingDirectionNatural);
}
