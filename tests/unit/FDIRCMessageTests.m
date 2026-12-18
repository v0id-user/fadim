#import "FDTest.h"
#import "FDIRCMessage.h"

FD_TEST(parsesSourceCommandAndTrailing)
{
	FDIRCMessage *message = [FDIRCMessage messageWithLine:@":nick!user@host.example PRIVMSG #fadim :hello there"];
	FDExpectEqualObjects(message.source, @"nick!user@host.example");
	FDExpectEqualObjects(message.sourceNick, @"nick");
	FDExpectEqualObjects(message.sourceUser, @"user");
	FDExpectEqualObjects(message.sourceHost, @"host.example");
	FDExpectEqualObjects(message.command, @"PRIVMSG");
	FDExpectEqualObjects(message.params, (@[@"#fadim", @"hello there"]));
}

FD_TEST(parsesTagsWithEscapes)
{
	FDIRCMessage *message = [FDIRCMessage messageWithLine:@"@time=2023-01-02T03:04:05.678Z;msgid=abc;+example=a\\sb\\:c\\\\d;empty;novalue= :srv NOTICE * :x"];
	FDExpectEqualObjects(message.tags[@"msgid"], @"abc");
	FDExpectEqualObjects(message.tags[@"+example"], @"a b;c\\d");
	FDExpectEqualObjects(message.tags[@"empty"], @"");
	FDExpectEqualObjects(message.tags[@"novalue"], @"");
	NSDate *expected = [NSDate dateWithTimeIntervalSince1970:1672628645.678];
	FDExpect(fabs(message.serverTime.timeIntervalSince1970 - expected.timeIntervalSince1970) < 0.0005);
}

FD_TEST(parsesWithoutTrailingAndWithEmptyTrailing)
{
	FDIRCMessage *message = [FDIRCMessage messageWithLine:@"MODE #chan +o nick"];
	FDExpectEqualObjects(message.params, (@[@"#chan", @"+o", @"nick"]));
	FDExpectEqualObjects(message.source, nil);

	FDIRCMessage *empty = [FDIRCMessage messageWithLine:@":srv TOPIC #chan :"];
	FDExpectEqualObjects(empty.params, (@[@"#chan", @""]));
}

FD_TEST(trailingKeepsColonsAndSpaces)
{
	FDIRCMessage *message = [FDIRCMessage messageWithLine:@"PRIVMSG #a ::) and  two  spaces "];
	FDExpectEqualObjects(message.lastParam, @":) and  two  spaces ");
}

FD_TEST(rejectsEmptyAndMalformedLines)
{
	FDExpect([FDIRCMessage messageWithLine:@""] == nil);
	FDExpect([FDIRCMessage messageWithLine:@"@tags-only"] == nil);
	FDExpect([FDIRCMessage messageWithLine:@":source-only"] == nil);
}

FD_TEST(serializesWithColonOnlyWhenNeeded)
{
	FDExpectEqualObjects(([FDIRCMessage messageWithCommand:@"JOIN" params:@[@"#fadim"]].line), @"JOIN #fadim");
	FDExpectEqualObjects(([FDIRCMessage messageWithCommand:@"PRIVMSG" params:@[@"#a", @"hi there"]].line), @"PRIVMSG #a :hi there");
	FDExpectEqualObjects(([FDIRCMessage messageWithCommand:@"PRIVMSG" params:@[@"#a", @":)"]].line), @"PRIVMSG #a ::)");
	FDExpectEqualObjects(([FDIRCMessage messageWithCommand:@"AWAY" params:@[@""]].line), @"AWAY :");
}

FD_TEST(serializationRemovesLineBreaks)
{
	// A newline inside a parameter must never start a second command.
	NSString *line = [FDIRCMessage messageWithCommand:@"PRIVMSG" params:@[@"#a", @"hi\r\nQUIT :bye"]].line;
	FDExpect([line rangeOfString:@"\n"].location == NSNotFound);
	FDExpect([line rangeOfString:@"\r"].location == NSNotFound);
}

FD_TEST(tagsRoundTrip)
{
	FDIRCMessage *message = [FDIRCMessage messageWithCommand:@"TAGMSG" params:@[@"#a"]];
	message.tags = @{@"+typing": @"active", @"+x": @"semi;colon space"};
	FDIRCMessage *parsed = [FDIRCMessage messageWithLine:message.line];
	FDExpectEqualObjects(parsed.tags, message.tags);
}

FD_TEST(serverTimeFormatsAndParses)
{
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1700000000.25];
	NSString *text = [FDIRCMessage serverTimeFromDate:date];
	FDExpectEqualObjects(text, @"2023-11-14T22:13:20.250Z");
	FDExpect(fabs([FDIRCMessage dateFromServerTime:text].timeIntervalSince1970 - 1700000000.25) < 0.0005);
	FDExpect([FDIRCMessage dateFromServerTime:@"2023-11-14T22:13:20Z"] != nil);
	FDExpect([FDIRCMessage dateFromServerTime:@"yesterday"] == nil);
	FDExpect([FDIRCMessage dateFromServerTime:@"2023-11-14T22:13:20+01:00"] == nil);
}

FD_TEST(sourceWithoutUserIsAServer)
{
	FDIRCMessage *message = [FDIRCMessage messageWithLine:@":irc.example.net 001 me :Welcome"];
	FDExpectEqualObjects(message.sourceNick, @"irc.example.net");
	FDExpect(message.sourceUser == nil);
	FDExpect(message.sourceHost == nil);
}
