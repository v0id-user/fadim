#import "FDTest.h"
#import "FDIRCSession.h"

/// Records everything a session reports, so tests can feed server lines and check the outcome.
@interface FDRecorder : NSObject <FDIRCSessionDelegate>
@property (nonatomic) NSMutableArray<NSString *> *sent;
@property (nonatomic) NSMutableArray<NSString *> *logged;
@property (nonatomic) NSMutableArray<FDIRCEvent *> *events;
@property (nonatomic) NSMutableArray<FDIRCChatMessage *> *messages;
@property (nonatomic) NSError *disconnectError;
@property (nonatomic) BOOL disconnected;
@property (nonatomic) BOOL registered;
@property (nonatomic) BOOL ready;
@property (nonatomic) NSMutableDictionary<NSString *, NSDate *> *lastSeen;
@property (nonatomic) NSMutableDictionary<NSString *, NSSet<NSString *> *> *lastSeenIDs;
// Move last-seen forward for each delivered message, as ESIRCAccount does.
@property (nonatomic) BOOL updatesLastSeen;
@property (nonatomic) NSMutableArray<NSNumber *> *secureDurations;
// For each event, whether the session said lines that arrived together were still being handled.
@property (nonatomic) NSMutableArray<NSNumber *> *eventsDuringReads;
@property (nonatomic) NSInteger readsHandled;
@end

/// Stands in for the socket: every line the session writes lands in the recorder, unredacted.
@interface FDTestConnection : FDIRCConnection
@property (nonatomic, weak) FDRecorder *recorder;
@end

@implementation FDTestConnection
- (void)sendLineData:(NSData *)line
{
	[self.recorder.sent addObject:[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding] ?: @"(not text)"];
}
@end

@implementation FDRecorder
- (instancetype)init
{
	if ((self = [super init])) {
		_sent = [NSMutableArray array];
		_logged = [NSMutableArray array];
		_events = [NSMutableArray array];
		_messages = [NSMutableArray array];
		_lastSeen = [NSMutableDictionary dictionary];
		_lastSeenIDs = [NSMutableDictionary dictionary];
		_secureDurations = [NSMutableArray array];
		_eventsDuringReads = [NSMutableArray array];
	}
	return self;
}
- (void)sessionDidRegister:(FDIRCSession *)session { self.registered = YES; }
- (void)sessionIsReady:(FDIRCSession *)session { self.ready = YES; }
- (void)session:(FDIRCSession *)session didDisconnectWithError:(NSError *)error { self.disconnected = YES; self.disconnectError = error; }
- (void)session:(FDIRCSession *)session didReceiveMessage:(FDIRCChatMessage *)message
{
	[self.messages addObject:message];
	if (self.updatesLastSeen && message.date) self.lastSeen[message.conversation.lowercaseString] = message.date;
}
- (void)session:(FDIRCSession *)session didReceiveEvent:(FDIRCEvent *)event
{
	[self.events addObject:event];
	[self.eventsDuringReads addObject:@(session.handlingReceivedLines)];
}
- (void)sessionDidHandleReceivedLines:(FDIRCSession *)session { self.readsHandled++; }
- (void)session:(FDIRCSession *)session logLine:(NSString *)line outgoing:(BOOL)outgoing { if (outgoing) [self.logged addObject:line]; }
- (void)session:(FDIRCSession *)session requiresSecureConnectionsFor:(NSTimeInterval)duration { [self.secureDurations addObject:@(duration)]; }
- (NSDate *)session:(FDIRCSession *)session lastSeenDateForConversation:(NSString *)conversation { return self.lastSeen[conversation.lowercaseString]; }
- (NSSet<NSString *> *)session:(FDIRCSession *)session lastSeenMessageIDsForConversation:(NSString *)conversation { return self.lastSeenIDs[conversation.lowercaseString]; }
- (FDIRCEvent *)lastEventOfType:(FDIRCEventType)type
{
	for (FDIRCEvent *event in self.events.reverseObjectEnumerator) if (event.type == type) return event;
	return nil;
}
@end

static FDIRCSession *MakeSession(FDRecorder *recorder, void (^configure)(FDIRCSessionConfiguration *configuration))
{
	FDIRCSessionConfiguration *configuration = [[FDIRCSessionConfiguration alloc] init];
	configuration.host = @"irc.example.net";
	configuration.nickname = @"me";
	configuration.username = @"me";
	configuration.realname = @"Me";
	configuration.floodBurst = 1000; // tests send without waiting
	if (configure) configure(configuration);
	FDIRCSession *session = [[FDIRCSession alloc] initWithConfiguration:configuration];
	session.delegate = recorder;
	FDTestConnection *connection = [[FDTestConnection alloc] initWithHost:configuration.host port:configuration.port useTLS:NO
	                                                   pinnedFingerprints:[NSSet set] queue:dispatch_get_main_queue()];
	connection.recorder = recorder;
	[session setValue:connection forKey:@"connection"];
	return session;
}

/// A session that went through CAP and registration with the given capabilities.
// Registers a session and keeps everything it sent along the way.
static FDIRCSession *RegisterSession(FDRecorder *recorder, NSString *caps)
{
	FDIRCSession *session = MakeSession(recorder, nil);
	[session connectionDidOpen:session.connection];
	[session handleLine:[@":irc.example.net CAP * LS :" stringByAppendingString:caps]];
	[session handleLine:[@":irc.example.net CAP me ACK :" stringByAppendingString:caps]];
	[session handleLine:@":irc.example.net 001 me :Welcome"];
	[session handleLine:@":irc.example.net 005 me PREFIX=(qaohv)~&@%+ CHANTYPES=# CHANMODES=beI,k,l,imnpst CASEMAPPING=rfc1459 NETWORK=Example :are supported"];
	[session handleLine:@":irc.example.net 376 me :End of MOTD"];
	return session;
}

static FDIRCSession *RegisteredSession(FDRecorder *recorder, NSString *caps)
{
	FDIRCSession *session = RegisterSession(recorder, caps);
	[recorder.sent removeAllObjects];
	return session;
}

FD_TEST(registersWithCapabilitiesAndEndsNegotiation)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, nil);
	[session connectionDidOpen:session.connection];
	FDExpectEqualObjects(recorder.sent.firstObject, @"CAP LS 302");
	[session handleLine:@":irc.example.net CAP * LS * :multi-prefix server-time sasl=PLAIN"];
	FDExpectEqual(recorder.sent.count, 1); // waits for the last LS line
	[session handleLine:@":irc.example.net CAP * LS :echo-message unknown-cap"];
	FDExpect([recorder.sent containsObject:@"NICK me"]);
	FDExpect([recorder.sent containsObject:@"USER me 0 * Me"]);
	FDExpect([recorder.sent containsObject:@"CAP REQ :multi-prefix server-time echo-message"]);
	FDExpect(![recorder.sent containsObject:@"CAP END"]);
	[session handleLine:@":irc.example.net CAP me ACK :multi-prefix server-time echo-message"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CAP END");
	FDExpect([session hasCapability:@"echo-message"]);
	FDExpect(![session hasCapability:@"unknown-cap"]);
	[session handleLine:@":irc.example.net 001 me_ :Welcome"];
	FDExpect(recorder.registered);
	FDExpectEqualObjects(session.nickname, @"me_");
}

FD_TEST(serverThatRejectsCAPIsRegisteredWithoutWaiting)
{
	// Servers from before IRCv3 answer CAP with 421 (unknown command) or 451 (not registered).
	for (NSString *reply in @[@":old.example.net 421 * CAP :Unknown command", @":old.example.net 451 * CAP :You have not registered"]) {
		FDRecorder *recorder = [[FDRecorder alloc] init];
		FDIRCSession *session = MakeSession(recorder, nil);
		[session connectionDidOpen:session.connection];
		FDExpectEqual(recorder.sent.count, 1);
		[session handleLine:reply];
		FDExpect([recorder.sent containsObject:@"NICK me"]);
		FDExpect([recorder.sent containsObject:@"USER me 0 * Me"]);
		FDExpect(![recorder.sent containsObject:@"CAP END"]);
		FDExpectEqual(recorder.events.count, 0);
	}
}

FD_TEST(refusedCapabilitiesEndNegotiation)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, nil);
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net CAP * LS :server-time message-tags"];
	FDExpect([recorder.sent containsObject:@"CAP REQ :server-time message-tags"]);
	[session handleLine:@":irc.example.net CAP * NAK :server-time message-tags"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CAP END");
	[session handleLine:@":irc.example.net 001 me :Welcome"];
	FDExpect(recorder.registered);
	FDExpect(![session hasCapability:@"server-time"]);
}

FD_TEST(authenticatesWithSASLPlain)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) {
		c.password = @"secret";
		c.saslUsername = @"account";
	});
	[session connectionDidOpen:session.connection];
	[session handleLine:@":srv CAP * LS :sasl=PLAIN,EXTERNAL"];
	FDExpect(![recorder.sent containsObject:@"PASS secret"]); // SASL is used instead of PASS
	FDExpect([recorder.sent containsObject:@"CAP REQ sasl"]);
	[session handleLine:@":srv CAP me ACK :sasl"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"AUTHENTICATE PLAIN");
	[session handleLine:@"AUTHENTICATE +"];
	NSData *plain = [@"account\0account\0secret" dataUsingEncoding:NSUTF8StringEncoding];
	FDExpectEqualObjects(recorder.sent.lastObject, [@"AUTHENTICATE " stringByAppendingString:[plain base64EncodedStringWithOptions:0]]);
	FDExpect(![recorder.sent containsObject:@"CAP END"]);
	[session handleLine:@":srv 900 me me!me@h account :You are now logged in"];
	[session handleLine:@":srv 903 me :SASL authentication successful"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CAP END");
}

FD_TEST(failedSASLDisconnectsWithAuthenticationError)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) { c.password = @"wrong"; });
	[session connectionDidOpen:session.connection];
	[session handleLine:@":srv CAP * LS :sasl"];
	[session handleLine:@":srv CAP me ACK :sasl"];
	[session handleLine:@"AUTHENTICATE +"];
	[session handleLine:@":srv 904 me :SASL authentication failed"];
	FDExpect(recorder.disconnected);
	FDExpectEqual(recorder.disconnectError.code, FDIRCSessionErrorAuthenticationFailed);
}

FD_TEST(requiredSASLNeverFallsBackToPass)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) {
		c.password = @"secret";
		c.authenticationMode = FDIRCAuthenticationSASLPlain;
	});
	[session connectionDidOpen:session.connection];
	[session handleLine:@":srv CAP * LS :multi-prefix"];
	FDExpect(recorder.disconnected);
	FDExpectEqual(recorder.disconnectError.code, FDIRCSessionErrorSASLUnavailable);
	for (NSString *line in recorder.sent) FDExpect([line rangeOfString:@"secret"].location == NSNotFound);
}

FD_TEST(automaticModeSendsPassWhenNoSASL)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) { c.password = @"bouncer"; });
	[session connectionDidOpen:session.connection];
	[session handleLine:@":srv CAP * LS :server-time"];
	NSUInteger pass = [recorder.sent indexOfObject:@"PASS bouncer"];
	NSUInteger nick = [recorder.sent indexOfObject:@"NICK me"];
	FDExpect(pass != NSNotFound && nick != NSNotFound && pass < nick);
}

FD_TEST(nickCollisionDuringRegistrationTriesAnotherNick)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, nil);
	[session connectionDidOpen:session.connection];
	[session handleLine:@":srv CAP * LS :"];
	[session handleLine:@":srv 433 * me :Nickname is already in use"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"NICK me_");
	[session handleLine:@":srv 433 * me_ :Nickname is already in use"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"NICK me__");
}

FD_TEST(tracksMembersModesNicksAndQuits)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"multi-prefix userhost-in-names");
	[session handleLine:@":me!me@h JOIN #Fadim"];
	[session handleLine:@":srv 353 me = #Fadim :@+alice!a@ha bob!b@hb me!me@h"];
	[session handleLine:@":srv 366 me #Fadim :End of NAMES"];
	FDIRCChannel *channel = [session channelNamed:@"#fadim"];
	FDExpect(channel.joined);
	FDExpectEqual(channel.members.count, 3);
	FDExpectEqualObjects(channel.members[@"alice"].modes, @"ov");
	FDExpectEqualObjects(channel.members[@"alice"].host, @"ha");

	[session handleLine:@":alice!a@ha MODE #Fadim +h-v bob alice"];
	FDExpectEqualObjects(channel.members[@"bob"].modes, @"h");
	FDExpectEqualObjects(channel.members[@"alice"].modes, @"o");

	[session handleLine:@":bob!b@hb NICK Robert"];
	FDExpect(channel.members[@"bob"] == nil);
	FDExpectEqualObjects(channel.members[@"robert"].nick, @"Robert");
	FDExpectEqualObjects([recorder lastEventOfType:FDIRCEventNick].channels, @[@"#Fadim"]);

	[session handleLine:@":Robert!b@hb QUIT :gone"];
	FDIRCEvent *quit = [recorder lastEventOfType:FDIRCEventQuit];
	FDExpectEqualObjects(quit.channels, @[@"#Fadim"]);
	FDExpectEqualObjects(quit.text, @"gone");
	FDExpectEqual(channel.members.count, 2);
}

FD_TEST(whoRepliesReachTheUserAndUpdateMembers)
{
	// Fadim sends WHO only when the user types /who, so every reply is an answer for them.
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":me!me@h JOIN #fadim"];
	[session handleLine:@":srv 353 me = #fadim :me alice"];
	[session handleLine:@":srv 366 me #fadim :End of NAMES"];
	[recorder.events removeAllObjects];
	[session handleLine:@":srv 352 me #fadim ali example.org srv alice G :0 Alice Liddell"];
	[session handleLine:@":srv 315 me #fadim :End of /WHO list."];
	NSMutableArray *texts = [NSMutableArray array];
	for (FDIRCEvent *event in recorder.events) {
		if (event.type == FDIRCEventInfo) [texts addObject:[NSString stringWithFormat:@"%@|%@", event.channel, event.text]];
	}
	FDExpectEqualObjects(texts, (@[@"#fadim|alice (ali@example.org) Alice Liddell, away", @"#fadim|End of /WHO list."]));
	FDIRCMember *alice = [session channelNamed:@"#fadim"].members[@"alice"];
	FDExpect(alice.away);
	FDExpectEqualObjects(alice.host, @"example.org");
}

FD_TEST(caseMappingFoldsBrackets)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	FDExpect([session name:@"Nick[]\\~" isEqualToName:@"nick{}|^"]);
}

FD_TEST(deliversChannelPrivateAndActionMessages)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":alice!a@h PRIVMSG #fadim :hello"];
	[session handleLine:@":alice!a@h PRIVMSG me :psst"];
	[session handleLine:@":alice!a@h PRIVMSG #fadim :\001ACTION waves\001"];
	[session handleLine:@":alice!a@h PRIVMSG @#fadim :ops only"];
	FDExpectEqual(recorder.messages.count, 4);
	FDExpectEqualObjects(recorder.messages[0].conversation, @"#fadim");
	FDExpect(recorder.messages[0].isChannel);
	FDExpectEqualObjects(recorder.messages[1].conversation, @"alice");
	FDExpect(!recorder.messages[1].isChannel);
	FDExpect(recorder.messages[2].isAction);
	FDExpectEqualObjects(recorder.messages[2].text, @"waves");
	FDExpectEqualObjects(recorder.messages[3].conversation, @"#fadim");
	FDExpectEqualObjects(recorder.messages[3].statusPrefix, @"@");
}

FD_TEST(serverNoticesAreNotConversations)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, nil);
	[session handleLine:@":irc.example.net NOTICE * :*** Looking up your hostname"];
	FDExpectEqual(recorder.messages.count, 0);
	FDExpectEqualObjects([recorder lastEventOfType:FDIRCEventNotice].text, @"*** Looking up your hostname");
}

FD_TEST(ctcpRepliesFollowPrivacySettings)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":alice!a@h PRIVMSG me :\001VERSION\001"];
	[session handleLine:@":alice!a@h PRIVMSG me :\001TIME\001"];
	FDExpectEqual(recorder.sent.count, 0);
	[session handleLine:@":alice!a@h PRIVMSG me :\001PING 12345\001"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"NOTICE alice :\001PING 12345\001");
	FDExpectEqual(recorder.messages.count, 0);
}

FD_TEST(ctcpRepliesAreRateLimited)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	for (int i = 0; i < 10; i++) [session handleLine:@":alice!a@h PRIVMSG me :\001PING 1\001"];
	FDExpectEqual(recorder.sent.count, 3);
}

FD_TEST(dccOffersAreRefused)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":mallory!m@h PRIVMSG me :\001DCC SEND file.exe 3232235777 5000 1024\001"];
	FDExpect([recorder lastEventOfType:FDIRCEventDCCRefused] != nil);
	FDExpectEqual(recorder.sent.count, 0);
	FDExpectEqual(recorder.messages.count, 0);
}

FD_TEST(echoOfOwnMessageIsDroppedButOtherClientsShow)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"echo-message");
	[session sendMessage:@"from here" to:@"#fadim" action:NO notice:NO];
	FDExpectEqualObjects(recorder.sent.lastObject, @"PRIVMSG #fadim :from here");
	[session handleLine:@"@msgid=1 :me!me@h PRIVMSG #fadim :from here"];
	FDExpectEqual(recorder.messages.count, 0);
	[session handleLine:@"@msgid=2 :me!me@h PRIVMSG #fadim :from my phone"];
	FDExpectEqual(recorder.messages.count, 1);
	FDExpect(recorder.messages[0].isOwn);
	[session handleLine:@"@msgid=3 :me!me@h PRIVMSG alice :private from my phone"];
	FDExpectEqualObjects(recorder.messages[1].conversation, @"alice");
}

FD_TEST(historyBatchIsMarkedAndDeduplicated)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch server-time message-tags chathistory");
	recorder.lastSeen[@"#fadim"] = [FDIRCMessage dateFromServerTime:@"2024-01-01T00:00:05.000Z"];
	[session handleLine:@":srv BATCH +h1 chathistory #fadim"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:01.000Z;msgid=a :alice!a@h PRIVMSG #fadim :already seen"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:09.000Z;msgid=b :alice!a@h PRIVMSG #fadim :missed"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:09.000Z;msgid=b :alice!a@h PRIVMSG #fadim :missed"];
	[session handleLine:@":srv BATCH -h1"];
	FDExpectEqual(recorder.messages.count, 1);
	FDExpectEqualObjects(recorder.messages[0].text, @"missed");
	FDExpect(recorder.messages[0].isHistory);
	FDExpectEqualObjects(recorder.messages[0].date, [FDIRCMessage dateFromServerTime:@"2024-01-01T00:00:09.000Z"]);

	[session handleLine:@"@msgid=c :alice!a@h PRIVMSG #fadim :live"];
	FDExpect(!recorder.messages[1].isHistory);
}

FD_TEST(replayedMessagesWithTheSameTimeAllShow)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch server-time message-tags chathistory");
	recorder.lastSeen[@"#fadim"] = [FDIRCMessage dateFromServerTime:@"2024-01-01T00:00:05.000Z"];
	recorder.updatesLastSeen = YES;
	[session handleLine:@":srv BATCH +h1 chathistory #fadim"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:09.000Z;msgid=a :alice!a@h PRIVMSG #fadim :missed one"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:09.000Z;msgid=b :alice!a@h PRIVMSG #fadim :missed two"];
	[session handleLine:@":srv BATCH -h1"];
	FDExpectEqual(recorder.messages.count, 2);

	// A later replay compares to what was shown by then.
	[session handleLine:@":srv BATCH +h2 chathistory #fadim"];
	[session handleLine:@"@batch=h2;time=2024-01-01T00:00:09.000Z;msgid=c :alice!a@h PRIVMSG #fadim :missed two"];
	[session handleLine:@":srv BATCH -h2"];
	FDExpectEqual(recorder.messages.count, 2);
}

FD_TEST(replayKeepsMessagesThatShareTheLastSeenMillisecond)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch server-time message-tags chathistory");
	recorder.lastSeen[@"#fadim"] = [FDIRCMessage dateFromServerTime:@"2024-01-01T00:00:05.000Z"];
	recorder.lastSeenIDs[@"#fadim"] = [NSSet setWithObject:@"a"];
	[session handleLine:@":me!me@h JOIN #fadim"];
	[session handleLine:@":srv 366 me #fadim :End of NAMES"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CHATHISTORY AFTER #fadim timestamp=2024-01-01T00:00:04.999Z 100");

	[session handleLine:@":srv BATCH +h1 chathistory #fadim"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:05.000Z;msgid=a :alice!a@h PRIVMSG #fadim :shown before the drop"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:05.000Z;msgid=b :alice!a@h PRIVMSG #fadim :same millisecond, missed"];
	[session handleLine:@"@batch=h1;time=2024-01-01T00:00:05.000Z :alice!a@h PRIVMSG #fadim :no msgid, cannot tell"];
	[session handleLine:@":srv BATCH -h1"];
	FDExpectEqual(recorder.messages.count, 1);
	FDExpectEqualObjects(recorder.messages[0].text, @"same millisecond, missed");
}

/// Feed a chathistory batch of messages numbered from first to last, one second apart from 00:01:00.
static void FeedHistoryPage(FDIRCSession *session, NSString *name, NSUInteger first, NSUInteger last)
{
	[session handleLine:[NSString stringWithFormat:@":srv BATCH +%@ chathistory #fadim", name]];
	for (NSUInteger n = first; n <= last; n++) {
		[session handleLine:[NSString stringWithFormat:@"@batch=%@;time=2024-01-01T00:%02lu:%02lu.000Z;msgid=m%lu :alice!a@h PRIVMSG #fadim :line %lu",
		                                               name, (unsigned long)(1 + n / 60), (unsigned long)(n % 60), (unsigned long)n, (unsigned long)n]];
	}
	[session handleLine:[NSString stringWithFormat:@":srv BATCH -%@", name]];
}

FD_TEST(missedHistoryIsFetchedPageByPageUntilAPageComesBackShort)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	recorder.updatesLastSeen = YES;
	FDIRCSession *session = RegisteredSession(recorder, @"batch server-time message-tags chathistory");
	recorder.lastSeen[@"#fadim"] = [FDIRCMessage dateFromServerTime:@"2024-01-01T00:00:30.000Z"];
	[session handleLine:@":me!me@h JOIN #fadim"];
	[session handleLine:@":srv 366 me #fadim :End of NAMES"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CHATHISTORY AFTER #fadim timestamp=2024-01-01T00:00:30.000Z 100");

	// A full page: what follows its last message is asked for, from a millisecond before it.
	FeedHistoryPage(session, @"p1", 1, 100);
	FDExpectEqualObjects(recorder.sent.lastObject, @"CHATHISTORY AFTER #fadim timestamp=2024-01-01T00:02:39.999Z 100");
	NSUInteger requests = recorder.sent.count;

	// The next page repeats the last message shown; it is dropped, and a short page ends the fetch.
	FeedHistoryPage(session, @"p2", 100, 130);
	FDExpectEqual(recorder.sent.count, requests);
	FDExpectEqual(recorder.messages.count, 130);
	FDExpectEqualObjects(recorder.messages.lastObject.text, @"line 130");
	for (NSUInteger n = 0; n < recorder.messages.count; n++) FDExpectEqualObjects(recorder.messages[n].text, ([NSString stringWithFormat:@"line %lu", (unsigned long)n + 1]));
}

FD_TEST(theFirstHistoryOfAConversationIsNotPaged)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch server-time message-tags chathistory");
	[session handleLine:@":me!me@h JOIN #fadim"];
	[session handleLine:@":srv 366 me #fadim :End of NAMES"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"CHATHISTORY LATEST #fadim * 50");
	NSUInteger requests = recorder.sent.count;
	FeedHistoryPage(session, @"p1", 1, 50);
	FDExpectEqual(recorder.sent.count, requests);
}

FD_TEST(ownMessagesToServicesFromTheBouncerHideThePassword)
{
	// Another client on the same bouncer identified, and the bouncer replays it: shown and kept without the password.
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"server-time");
	NSString *old = [FDIRCMessage serverTimeFromDate:[NSDate dateWithTimeIntervalSinceNow:-3600]];
	[session handleLine:[NSString stringWithFormat:@"@time=%@ :me!me@h PRIVMSG NickServ :IDENTIFY hunter2", old]];
	FDExpect(recorder.messages.lastObject.isOwn);
	FDExpectEqualObjects(recorder.messages.lastObject.conversation, @"NickServ");
	FDExpectEqualObjects(recorder.messages.lastObject.text, @"IDENTIFY ••••••");
	[session handleLine:[NSString stringWithFormat:@"@time=%@ :alice!a@h PRIVMSG me :IDENTIFY hunter2", old]];
	FDExpectEqualObjects(recorder.messages.lastObject.text, @"IDENTIFY hunter2");
}

FD_TEST(bouncerReplayWithoutBatchIsHistory)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"server-time");
	NSString *old = [FDIRCMessage serverTimeFromDate:[NSDate dateWithTimeIntervalSinceNow:-3600]];
	[session handleLine:[NSString stringWithFormat:@"@time=%@ :alice!a@h PRIVMSG #fadim :from the buffer", old]];
	FDExpect(recorder.messages.lastObject.isHistory);
}

FD_TEST(historyIsNotAskedOfAServerWithoutIt)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisterSession(recorder, @"batch server-time");
	[session handleLine:@":me!me@h JOIN #fadim"];
	[session handleLine:@":srv 366 me #fadim :End of NAMES"];
	for (NSString *line in recorder.sent) FDExpect(![line hasPrefix:@"CHATHISTORY"] && ![line hasPrefix:@"PRIVMSG"]);
}

FD_TEST(zncPlaybackIsUsedOnlyWithoutChathistory)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisterSession(recorder, @"znc.in/playback");
	FDExpect([recorder.sent.lastObject hasPrefix:@"PRIVMSG *playback :PLAY * "]);
	[session handleLine:@":me!me@h PRIVMSG *playback :PLAY * 0.000"];
	FDExpectEqual(recorder.messages.count, 0);

	FDRecorder *other = [[FDRecorder alloc] init];
	RegisterSession(other, @"znc.in/playback batch server-time chathistory");
	for (NSString *line in other.sent) FDExpect(![line hasPrefix:@"PRIVMSG *playback"]);
}

FD_TEST(multilineBatchBecomesOneMessage)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch draft/multiline message-tags");
	[session handleLine:@"@msgid=m1 :alice!a@h BATCH +ml draft/multiline #fadim"];
	[session handleLine:@"@batch=ml :alice!a@h PRIVMSG #fadim :line one"];
	[session handleLine:@"@batch=ml :alice!a@h PRIVMSG #fadim :line two"];
	[session handleLine:@"@batch=ml;draft/multiline-concat :alice!a@h PRIVMSG #fadim : continued"];
	[session handleLine:@":alice!a@h BATCH -ml"];
	FDExpectEqual(recorder.messages.count, 1);
	FDExpectEqualObjects(recorder.messages[0].text, @"line one\nline two continued");
}

/// Sends text to #fadim and returns the text of each message that went out, after checking that the server
/// can pass it on: with the longest address in front and a line break, a line has 512 bytes at most.
static NSArray<NSString *> *SentPieces(NSString *text)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session sendMessage:text to:@"#fadim" action:NO notice:NO];
	NSString *host = [@"" stringByPaddingToLength:63 withString:@"h" startingAtIndex:0];
	NSMutableArray *pieces = [NSMutableArray array];
	for (NSString *line in recorder.sent) {
		NSString *relayed = [NSString stringWithFormat:@":me!~longusers@%@ %@\r\n", host, line];
		FDExpect([relayed lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 512);
		[pieces addObject:[FDIRCMessage messageWithLine:line].lastParam ?: @"(not a message)"];
	}
	return pieces;
}

FD_TEST(longMessagesSplitBetweenWordsAndNeverInsideACharacter)
{
	NSString *words = [@"" stringByPaddingToLength:1199 withString:@"مرحبا " startingAtIndex:0];
	NSArray<NSString *> *pieces = SentPieces(words);
	FDExpect(pieces.count > 1);
	FDExpectEqualObjects([pieces componentsJoinedByString:@" "], words);

	// One emoji of four people joined together, 25 bytes long, and no space to split at.
	NSString *family = @"👨‍👩‍👧‍👦";
	NSString *families = [@"" stringByPaddingToLength:family.length * 60 withString:family startingAtIndex:0];
	pieces = SentPieces(families);
	FDExpect(pieces.count > 1);
	FDExpectEqualObjects([pieces componentsJoinedByString:@""], families);
	for (NSString *piece in pieces) FDExpectEqual(piece.length % family.length, 0);
}

FD_TEST(sendingMultipleLinesUsesSeparateMessagesWithoutMultiline)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session sendMessage:@"one\ntwo" to:@"#fadim" action:NO notice:NO];
	FDExpectEqualObjects(recorder.sent, (@[@"PRIVMSG #fadim one", @"PRIVMSG #fadim two"]));
}

FD_TEST(sendingMultipleLinesUsesBatchWithMultiline)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"batch message-tags draft/multiline");
	[session sendMessage:@"one\ntwo" to:@"#fadim" action:NO notice:NO];
	FDExpectEqual(recorder.sent.count, 4);
	FDExpect([recorder.sent[0] hasPrefix:@"BATCH +"]);
	FDExpect([recorder.sent[1] hasPrefix:@"@batch="]);
	FDExpect([recorder.sent[3] hasPrefix:@"BATCH -"]);
}

FD_TEST(joinFailureIsReportedForTheChannel)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":srv 475 me #secret :Cannot join channel (+k)"];
	FDIRCEvent *event = [recorder lastEventOfType:FDIRCEventError];
	FDExpectEqualObjects(event.channel, @"#secret");
	FDExpect(event.flag);
}

FD_TEST(plaintextConnectionToAServerRequiringTLSClosesBeforeRegistering)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *configuration) {
		configuration.useTLS = NO;
		configuration.password = @"hunter2";
	});
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net CAP * LS * :multi-prefix sasl=PLAIN"];
	[session handleLine:@":irc.example.net CAP * LS :sts=port=6697,duration=300 server-time"];
	FDExpectEqualObjects(recorder.sent, (@[@"CAP LS 302"]));
	FDExpect(recorder.disconnected);
	FDExpectEqualObjects(recorder.disconnectError.domain, FDIRCSessionErrorDomain);
	FDExpectEqual(recorder.disconnectError.code, FDIRCSessionErrorSecureConnectionRequired);
	FDExpectEqualObjects(recorder.disconnectError.userInfo[FDIRCSessionSecurePortKey], @6697);
	FDExpectEqual(recorder.secureDurations.count, 0);
}

FD_TEST(plaintextAdvertisementWithoutAPortIsIgnored)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *configuration) {
		configuration.useTLS = NO;
	});
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net CAP * LS :sts=duration=300 server-time"];
	FDExpect(!recorder.disconnected);
	FDExpect([recorder.sent containsObject:@"NICK me"]);
	FDExpect(![[recorder.sent componentsJoinedByString:@" "] containsString:@"sts"]);
}

FD_TEST(secureConnectionReportsHowLongTLSIsRequired)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *configuration) {
		configuration.useTLS = YES;
		configuration.port = 6697;
	});
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net CAP * LS :cap-notify sts=port=6697,duration=2592000,preload"];
	FDExpect(!recorder.disconnected);
	FDExpectEqualObjects(recorder.secureDurations, (@[@2592000]));
	FDExpectEqualObjects(session.secureConnectionDuration, @2592000);
	// sts is never requested.
	FDExpect(![[recorder.sent componentsJoinedByString:@" "] containsString:@"sts"]);
	[session handleLine:@":irc.example.net CAP me ACK :cap-notify"];
	[session handleLine:@":irc.example.net 001 me :Welcome"];
	// A new advertisement, here ending the policy, is reported too; a DEL is ignored.
	[session handleLine:@":irc.example.net CAP me NEW :sts=duration=0"];
	[session handleLine:@":irc.example.net CAP me DEL :sts"];
	FDExpectEqualObjects(recorder.secureDurations, (@[@2592000, @0]));
	FDExpectEqualObjects(session.secureConnectionDuration, @0);
}

FD_TEST(savedContactsAreWatchedOnceTheServerSaysItHasMonitor)
{
	// The account asks as soon as it is welcomed, before ISUPPORT.
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, nil);
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net CAP * LS :"];
	[session handleLine:@":irc.example.net 001 me :Welcome"];
	[session monitorNicks:@[@"buddy", @"pal"]];
	[session unmonitorNicks:@[@"pal"]];
	[session handleLine:@":irc.example.net 005 me MONITOR=100 :are supported"];
	FDExpect(![recorder.sent containsObject:@"MONITOR + buddy"]);
	[session handleLine:@":irc.example.net 376 me :End of MOTD"];
	FDExpectEqualObjects([recorder.sent filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'MONITOR'"]], (@[@"MONITOR + buddy"]));

	// Without MONITOR nothing is sent.
	FDRecorder *other = [[FDRecorder alloc] init];
	FDIRCSession *plain = MakeSession(other, nil);
	[plain connectionDidOpen:plain.connection];
	[plain handleLine:@":irc.example.net CAP * LS :"];
	[plain handleLine:@":irc.example.net 001 me :Welcome"];
	[plain monitorNicks:@[@"buddy"]];
	[plain handleLine:@":irc.example.net 376 me :End of MOTD"];
	FDExpect(![[other.sent componentsJoinedByString:@"\n"] containsString:@"MONITOR"]);
}

FD_TEST(aChannelAskedForTwiceIsJoinedOnce)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session joinChannel:@"#fadim" key:nil];
	[session joinChannel:@"#FADIM" key:nil];
	FDExpectEqualObjects(recorder.sent, (@[@"JOIN #fadim"]));
	// Refused, it can be asked for again; joined and parted, too.
	[session handleLine:@":srv 474 me #fadim :Cannot join channel (+b)"];
	[session joinChannel:@"#fadim" key:nil];
	[session handleLine:@":me!u@h JOIN #fadim"];
	[session handleLine:@":me!u@h PART #fadim"];
	[session joinChannel:@"#fadim" key:nil];
	FDExpectEqualObjects(recorder.sent, (@[@"JOIN #fadim", @"JOIN #fadim", @"JOIN #fadim"]));
}

FD_TEST(whoisRepliesAreCollected)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@":srv 311 me alice a host.example * :Alice A"];
	[session handleLine:@":srv 319 me alice :@#fadim #other"];
	[session handleLine:@":srv 330 me alice alice_acct :is logged in as"];
	[session handleLine:@":srv 671 me alice :is using a secure connection"];
	[session handleLine:@":srv 318 me alice :End of WHOIS"];
	FDIRCEvent *event = [recorder lastEventOfType:FDIRCEventWhois];
	FDExpectEqualObjects(event.info[@"realname"], @"Alice A");
	FDExpectEqualObjects(event.info[@"account"], @"alice_acct");
	FDExpectEqualObjects(event.info[@"channels"], @"@#fadim #other");
	FDExpectEqualObjects(event.info[@"secure"], @YES);
}

FD_TEST(pingIsAnsweredImmediately)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	[session handleLine:@"PING :token123"];
	FDExpectEqualObjects(recorder.sent.lastObject, @"PONG token123");
}

@interface FDIRCSession (FDKeepaliveTesting)
- (void)checkKeepalive;
@end

/// Sets how long ago the session last heard from the server.
static void SetSilence(FDIRCSession *session, NSTimeInterval seconds)
{
	[session setValue:@(CFAbsoluteTimeGetCurrent() - seconds) forKey:@"lastReceived"];
}

FD_TEST(silentServerIsPingedOnceThenGivenUp)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	SetSilence(session, 60);
	[session checkKeepalive];
	FDExpectEqual(recorder.sent.count, (NSUInteger)0);
	// Past 90 s of silence: one PING, and no second one while it is unanswered.
	SetSilence(session, 91);
	[session checkKeepalive];
	[session checkKeepalive];
	FDExpectEqual(recorder.sent.count, (NSUInteger)1);
	FDExpect([recorder.sent.firstObject hasPrefix:@"PING "]);
	FDExpect(!recorder.disconnected);
	// Still unanswered a minute later: the connection is given up, so the account reconnects.
	SetSilence(session, 151);
	[session checkKeepalive];
	FDExpect(recorder.disconnected);
	FDExpectEqualObjects(recorder.disconnectError.domain, FDIRCSessionErrorDomain);
	FDExpectEqual(recorder.disconnectError.code, (NSInteger)FDIRCSessionErrorPingTimedOut);
}

@interface FDIRCConnection (FDReadTesting)
- (void)takeData:(NSData *)bytes;
@end

// What the account relies on to update a member list once per read, not once per line.
FD_TEST(linesThatArriveTogetherAreAllHandledBeforeTheReadEnds)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	session.connection.delegate = session;
	[session handleLine:@":me!me@h JOIN #fadim"];
	[recorder.events removeAllObjects];
	[recorder.eventsDuringReads removeAllObjects];

	[session.connection takeData:[@":a!u@h JOIN #fadim\r\n:b!u@h JOIN #fadim\r\n:a!u@h PART #fadim\r\n:c!u@h JO" dataUsingEncoding:NSUTF8StringEncoding]];
	FDExpectEqual(recorder.events.count, (NSUInteger)3);
	FDExpectEqualObjects(recorder.eventsDuringReads, (@[@YES, @YES, @YES]));
	FDExpectEqual(recorder.readsHandled, (NSInteger)1);
	FDExpect(!session.handlingReceivedLines);

	// The rest of a line is a read of its own; bytes with no complete line are not.
	[session.connection takeData:[@"IN #fadim\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
	FDExpectEqual(recorder.events.count, (NSUInteger)4);
	FDExpectEqual(recorder.readsHandled, (NSInteger)2);
	[session.connection takeData:[@":d!u@h JO" dataUsingEncoding:NSUTF8StringEncoding]];
	FDExpectEqual(recorder.readsHandled, (NSInteger)2);
	FDExpect(!session.handlingReceivedLines);
}

FD_TEST(anyLineFromTheServerAnswersTheKeepalive)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"");
	SetSilence(session, 91);
	[session checkKeepalive];
	FDExpectEqual(recorder.sent.count, (NSUInteger)1);
	[session connection:session.connection didReceiveLine:[@":irc.example.net NOTICE me :still here" dataUsingEncoding:NSUTF8StringEncoding]];
	[session checkKeepalive];
	FDExpectEqual(recorder.sent.count, (NSUInteger)1);
	FDExpect(!recorder.disconnected);
	// The next silence starts a new round: another PING, not a disconnect.
	SetSilence(session, 151);
	[session checkKeepalive];
	FDExpectEqual(recorder.sent.count, (NSUInteger)2);
	FDExpect(!recorder.disconnected);
}

FD_TEST(queuedLinesAreSentBeforeQuit)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) { c.floodBurst = 5; c.floodInterval = 60; });
	[session connectionDidOpen:session.connection];
	[session handleLine:@":irc.example.net 001 me :Welcome"];
	[recorder.sent removeAllObjects];
	for (int i = 0; i < 12; i++) [session sendMessage:[NSString stringWithFormat:@"line %d", i] to:@"#c" action:NO notice:NO];
	FDExpect(recorder.sent.count < 12);
	[session disconnectWithMessage:@"bye"];
	FDExpectEqual(recorder.sent.count, (NSUInteger)13);
	FDExpectEqualObjects(recorder.sent[11], @"PRIVMSG #c :line 11");
	FDExpectEqualObjects(recorder.sent.lastObject, @"QUIT bye");
}

FD_TEST(passwordsNeverReachTheLog)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = MakeSession(recorder, ^(FDIRCSessionConfiguration *c) {
		c.password = @"hunter2";
		c.authenticationMode = FDIRCAuthenticationServerPassword;
	});
	[session connectionDidOpen:session.connection];
	[session sendLine:@"PRIVMSG NickServ :IDENTIFY hunter2"];
	FDExpect([recorder.sent containsObject:@"PASS hunter2"]);
	FDExpect(recorder.logged.count > 0);
	for (NSString *line in recorder.logged) FDExpect([line rangeOfString:@"hunter2"].location == NSNotFound);
}

FD_TEST(readMarkerAndTypingEvents)
{
	FDRecorder *recorder = [[FDRecorder alloc] init];
	FDIRCSession *session = RegisteredSession(recorder, @"draft/read-marker message-tags");
	[session handleLine:@":srv MARKREAD #fadim timestamp=2024-01-01T00:00:00.000Z"];
	FDExpectEqualObjects([recorder lastEventOfType:FDIRCEventReadMarker].channel, @"#fadim");
	[session handleLine:@"@+typing=active :alice!a@h TAGMSG me"];
	FDIRCEvent *typing = [recorder lastEventOfType:FDIRCEventTyping];
	FDExpectEqualObjects(typing.channel, @"alice");
	FDExpectEqualObjects(typing.text, @"active");
	[session markRead:@"#fadim" date:[NSDate dateWithTimeIntervalSince1970:0]];
	FDExpectEqualObjects(recorder.sent.lastObject, @"MARKREAD #fadim timestamp=1970-01-01T00:00:00.000Z");
}
