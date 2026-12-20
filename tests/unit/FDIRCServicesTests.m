#import "FDTest.h"
#import "FDIRCServices.h"

static NSString *Hidden(NSString *target, NSString *text)
{
	return FDIRCServicesTextHidingSecrets(target, text);
}

FD_TEST(passwordsToNickServAreHidden)
{
	FDExpectEqualObjects(Hidden(@"NickServ", @"IDENTIFY hunter2"), @"IDENTIFY ••••••");
	FDExpectEqualObjects(Hidden(@"nickserv", @"identify fadim hunter2"), @"identify •••••• ••••••");
	FDExpectEqualObjects(Hidden(@"NickServ@services.example.net", @"id hunter2"), @"id ••••••");
	FDExpectEqualObjects(Hidden(@"NS", @"REGISTER hunter2 me@example.net"), @"REGISTER •••••• ••••••");
	FDExpectEqualObjects(Hidden(@"NickServ", @"GHOST fadim hunter2"), @"GHOST fadim ••••••");
	FDExpectEqualObjects(Hidden(@"NickServ", @"SET PASSWORD hunter2"), @"SET PASSWORD ••••••");
	FDExpectEqualObjects(Hidden(@"NickServ", @"SASET fadim password hunter2"), @"SASET fadim password ••••••");
	FDExpectEqualObjects(Hidden(@"NickServ", @"PASSWD old-one new-one new-one"), @"PASSWD •••••• •••••• ••••••");
	FDExpectEqualObjects(Hidden(@"Q@CServe.quakenet.org", @"AUTH fadim hunter2"), @"AUTH •••••• ••••••");
	FDExpectEqualObjects(Hidden(@"X", @"login fadim hunter2"), @"login •••••• ••••••");
	FDExpectEqualObjects(Hidden(@"ChanServ", @"IDENTIFY #fadim hunter2"), @"IDENTIFY #fadim ••••••");
}

FD_TEST(otherMessagesAreLeftAlone)
{
	FDExpect(Hidden(@"NickServ", @"INFO fadim") == nil);
	FDExpect(Hidden(@"NickServ", @"GHOST fadim") == nil);
	FDExpect(Hidden(@"NickServ", @"SET EMAIL me@example.net") == nil);
	FDExpect(Hidden(@"ChanServ", @"REGISTER #fadim") == nil);
	FDExpect(Hidden(@"alice", @"identify hunter2") == nil);
	FDExpect(Hidden(@"#fadim", @"IDENTIFY hunter2") == nil);
}

FD_TEST(protocolLinesHidePasswordsForTheDebugLog)
{
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"PASS hunter2"), @"PASS ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"AUTHENTICATE ZmFkaW0AZmFkaW0AaHVudGVyMg=="), @"AUTHENTICATE ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"OPER admin hunter2"), @"OPER admin ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"PRIVMSG NickServ :IDENTIFY hunter2"), @"PRIVMSG NickServ :IDENTIFY ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"@time=2024-01-01T00:00:00.000Z :me!me@h PRIVMSG NickServ :identify hunter2"),
	                     @"@time=2024-01-01T00:00:00.000Z :me!me@h PRIVMSG NickServ :identify ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"ns identify hunter2"), @"ns identify ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"NICKSERV :IDENTIFY hunter2"), @"NICKSERV :IDENTIFY ••••••");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"PRIVMSG #fadim :identify hunter2"), @"PRIVMSG #fadim :identify hunter2");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"PING :irc.example.net"), @"PING :irc.example.net");
	FDExpectEqualObjects(FDIRCLineHidingSecrets(@"QUIT"), @"QUIT");
}
