#import "FDTest.h"
#import "FDIRCLink.h"

static FDIRCLink *Link(NSString *string)
{
	return [FDIRCLink linkWithURL:[NSURL URLWithString:string]];
}

FD_TEST(linkWithoutPrefixNamesAChannel)
{
	FDIRCLink *link = Link(@"irc://irc.example.org/fadim");
	FDExpectEqualObjects(link.host, @"irc.example.org");
	FDExpect(link.port == 0);
	FDExpect(!link.useTLS);
	FDExpectEqualObjects(link.target, @"#fadim");
	FDExpect(!link.targetIsNick);
	FDExpect(link.key == nil);
}

FD_TEST(ircsLinkUsesTLSAndItsPort)
{
	FDIRCLink *link = Link(@"ircs://irc.example.org:6697/%23fadim");
	FDExpect(link.useTLS);
	FDExpect(link.port == 6697);
	FDExpectEqualObjects(link.target, @"#fadim");
}

FD_TEST(channelWrittenAsFragmentKeepsItsPrefixes)
{
	FDExpectEqualObjects(Link(@"irc://irc.example.org/#fadim").target, @"#fadim");
	FDExpectEqualObjects(Link(@"irc://irc.example.org/##fadim").target, @"##fadim");
	FDExpectEqualObjects(Link(@"irc://irc.example.org/&local").target, @"&local");
}

FD_TEST(isnickFlagNamesAPrivateChat)
{
	FDIRCLink *link = Link(@"irc://irc.example.org/someone,isnick");
	FDExpectEqualObjects(link.target, @"someone");
	FDExpect(link.targetIsNick);
}

FD_TEST(keyComesFromTheQuery)
{
	FDExpectEqualObjects(Link(@"irc://irc.example.org/fadim?secret").key, @"secret");
	FDExpectEqualObjects(Link(@"irc://irc.example.org/fadim,needkey?key=secret").key, @"secret");
	FDExpectEqualObjects(Link(@"irc://irc.example.org/#fadim?secret").key, @"secret");
	FDExpectEqualObjects(Link(@"irc://irc.example.org/#fadim?secret").target, @"#fadim");
}

FD_TEST(serverOnlyLinkHasNoTarget)
{
	FDIRCLink *link = Link(@"irc://irc.example.org");
	FDExpectEqualObjects(link.host, @"irc.example.org");
	FDExpect(link.target == nil);
	FDExpect(Link(@"irc://irc.example.org/").target == nil);
}

FD_TEST(refusesLinksNoServerCouldAccept)
{
	FDExpect(Link(@"http://irc.example.org/fadim") == nil);
	FDExpect(Link(@"irc:///fadim") == nil);
	FDExpect(Link(@"irc://irc.example.org/bad%20channel") == nil);
	FDExpect(Link(@"irc://irc.example.org/fadim%0D%0AQUIT") == nil);
	FDExpect(Link(@"irc://irc.example.org/fadim?a%20key") == nil);
	FDExpect([FDIRCLink linkWithURL:nil] == nil);
}
