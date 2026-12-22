/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDIRCSession.h"
#import "FDIRCFormatting.h"
#import "FDIRCServices.h"
#import "FDIRCSTS.h"

NSErrorDomain const FDIRCSessionErrorDomain = @"FDIRCSessionErrorDomain";
NSString *const FDIRCSessionSecurePortKey = @"FDIRCSessionSecurePort";

// Capabilities requested whenever the server offers them. sasl is added only when it will be used.
static NSArray<NSString *> *FDWantedCapabilities(void)
{
	return @[@"multi-prefix", @"server-time", @"message-tags", @"batch", @"echo-message", @"account-tag",
	         @"account-notify", @"extended-join", @"away-notify", @"userhost-in-names", @"chghost",
	         @"cap-notify", @"invite-notify", @"setname", @"chathistory", @"draft/chathistory",
	         @"draft/event-playback", @"draft/read-marker", @"draft/multiline", @"znc.in/server-time-iso",
	         @"znc.in/playback", @"znc.in/self-message"];
}

static const NSTimeInterval FDCapabilityWait = 5.0;
static const NSTimeInterval FDRegistrationTimeout = 60.0;
static const NSTimeInterval FDReadyWait = 15.0;
static const NSTimeInterval FDPingAfterIdle = 90.0;
static const NSTimeInterval FDPingTimeout = 60.0;
static const NSUInteger FDRecentMessageIDs = 4000;
// Pages of missed history fetched for one conversation after a reconnect, at the server's limit each.
static const NSUInteger FDHistoryPageLimit = 50;

@implementation FDIRCSessionConfiguration
- (instancetype)init
{
	if ((self = [super init])) {
		_host = @"";
		_port = 6697;
		_useTLS = YES;
		_pinnedFingerprints = [NSSet set];
		_nickname = @"fadim";
		_username = @"fadim";
		_realname = @"Fadim User";
		_encoding = NSUTF8StringEncoding;
		_ctcpReplies = FDIRCCTCPReplyPing | FDIRCCTCPReplyClientInfo;
		_versionReply = @"Fadim";
		_floodBurst = 5;
		_floodInterval = 0.5;
	}
	return self;
}
- (void)dealloc
{
	if (_clientIdentity) CFRelease(_clientIdentity);
}
- (void)setClientIdentity:(SecIdentityRef)clientIdentity
{
	if (clientIdentity) CFRetain(clientIdentity);
	if (_clientIdentity) CFRelease(_clientIdentity);
	_clientIdentity = clientIdentity;
}
- (id)copyWithZone:(NSZone *)zone
{
	FDIRCSessionConfiguration *copy = [[FDIRCSessionConfiguration alloc] init];
	copy.host = self.host;
	copy.port = self.port;
	copy.useTLS = self.useTLS;
	copy.pinnedFingerprints = self.pinnedFingerprints;
	copy.clientIdentity = self.clientIdentity;
	copy.nickname = self.nickname;
	copy.username = self.username;
	copy.realname = self.realname;
	copy.password = self.password;
	copy.authenticationMode = self.authenticationMode;
	copy.saslUsername = self.saslUsername;
	copy.encoding = self.encoding;
	copy.ctcpReplies = self.ctcpReplies;
	copy.versionReply = self.versionReply;
	copy.floodBurst = self.floodBurst;
	copy.floodInterval = self.floodInterval;
	return copy;
}
@end

@implementation FDIRCEvent
- (NSString *)description
{
	return [NSString stringWithFormat:@"<FDIRCEvent %ld channel=%@ nick=%@ other=%@ text=%@ self=%d history=%d>",
	        (long)self.type, self.channel, self.nick, self.otherNick, self.text, self.isSelf, self.isHistory];
}
@end

@implementation FDIRCChatMessage
- (NSString *)description
{
	return [NSString stringWithFormat:@"<FDIRCChatMessage %@ <%@> %@ own=%d history=%d action=%d notice=%d>",
	        self.conversation, self.nick, self.text, self.isOwn, self.isHistory, self.isAction, self.isNotice];
}
@end

@implementation FDIRCMember
- (instancetype)init
{
	if ((self = [super init])) _modes = @"";
	return self;
}
@end

@implementation FDIRCChannel
- (instancetype)init
{
	if ((self = [super init])) _members = [NSMutableDictionary dictionary];
	return self;
}
@end

typedef NS_ENUM(NSInteger, FDSASLState) {
	FDSASLIdle,
	FDSASLInProgress,
	FDSASLDone,
};

@interface FDIRCBatch : NSObject
@property (nonatomic, copy) NSString *type;
@property (nonatomic, copy) NSArray<NSString *> *params;
@property (nonatomic, copy, nullable) NSString *parent;
@property (nonatomic, strong) NSMutableArray<FDIRCMessage *> *messages;
/// For replayed history: how many messages the batch held, and the time of the last.
@property (nonatomic) NSUInteger count;
@property (nonatomic, nullable) NSDate *lastTime;
@end
@implementation FDIRCBatch
@end

@interface FDIRCSession ()
@property (nonatomic, readwrite, nullable) FDIRCConnection *connection;
@property (nonatomic, readwrite) BOOL connected;
@property (nonatomic, readwrite) BOOL registered;
@property (nonatomic, readwrite) NSString *nickname;
@property (nonatomic, readwrite, nullable) NSString *serverName;
@property (nonatomic, readwrite, nullable) NSString *ownAccount;
@property (nonatomic, readwrite, nullable) NSString *awayMessage;
@end

@implementation FDIRCSession {
	NSMutableDictionary<NSString *, NSString *> *_availableCaps;
	NSMutableSet<NSString *> *_enabledCaps;
	NSMutableSet<NSString *> *_requestedCaps;
	BOOL _capLSDone;
	BOOL _capEnded;
	BOOL _sentRegistration;
	BOOL _usingSASL;
	FDSASLState _saslState;
	NSUInteger _nickAttempt;

	NSMutableDictionary<NSString *, NSString *> *_isupport;
	NSString *_prefixModes;
	NSString *_prefixChars;
	NSString *_chanTypes;
	NSArray<NSString *> *_chanModes;
	NSString *_caseMapping;

	NSMutableDictionary<NSString *, FDIRCChannel *> *_channels;
	NSMutableDictionary<NSString *, NSMutableArray<FDIRCMember *> *> *_pendingNames;
	// Folded channel name → when JOIN was sent, until the server answers it.
	NSMutableDictionary<NSString *, NSDate *> *_joinsSent;
	// Nicks to watch, asked for before the server said whether it has MONITOR.
	NSMutableOrderedSet<NSString *> *_monitorWhenReady;
	NSMutableDictionary<NSString *, FDIRCBatch *> *_batches;
	NSMutableDictionary<NSString *, NSMutableDictionary *> *_whois;
	NSMutableArray *_channelList;
	NSMutableArray<NSString *> *_motd;
	BOOL _motdRequested;
	BOOL _ready;

	NSMutableArray<NSString *> *_sendQueue;
	double _tokens;
	CFAbsoluteTime _lastRefill;
	dispatch_source_t _sendTimer;

	dispatch_source_t _keepaliveTimer;
	dispatch_source_t _registrationTimer;
	dispatch_source_t _capabilityTimer;
	dispatch_source_t _readyTimer;
	CFAbsoluteTime _lastReceived;
	BOOL _pingOutstanding;
	NSDate *_registeredAt;

	NSMutableOrderedSet<NSString *> *_recentMsgids;
	// Last-seen time of each conversation when its current replay began; showing a replayed message
	// moves the live last-seen time forward, and later messages of the same replay must not compare to that.
	NSMutableDictionary<NSString *, id> *_historyCutoffs;
	NSMutableArray<NSString *> *_pendingEchoes;
	NSMutableArray<NSDate *> *_ctcpReplyTimes;
	NSMutableSet<NSString *> *_historyRequested;
	// Conversations whose missed history is being fetched page by page: where the last page began, and
	// how many pages were asked for.
	NSMutableDictionary<NSString *, NSDate *> *_historyPageStart;
	NSMutableDictionary<NSString *, NSNumber *> *_historyPages;
	BOOL _quitting;
	BOOL _closed;
}

- (instancetype)initWithConfiguration:(FDIRCSessionConfiguration *)configuration
{
	if ((self = [super init])) {
		_configuration = [configuration copy];
		_nickname = _configuration.nickname;
		_availableCaps = [NSMutableDictionary dictionary];
		_enabledCaps = [NSMutableSet set];
		_requestedCaps = [NSMutableSet set];
		_isupport = [NSMutableDictionary dictionary];
		_prefixModes = @"ov";
		_prefixChars = @"@+";
		_chanTypes = @"#&";
		_chanModes = @[@"beI", @"k", @"l", @"imnpst"];
		_caseMapping = @"rfc1459";
		_channels = [NSMutableDictionary dictionary];
		_pendingNames = [NSMutableDictionary dictionary];
		_joinsSent = [NSMutableDictionary dictionary];
		_monitorWhenReady = [NSMutableOrderedSet orderedSet];
		_batches = [NSMutableDictionary dictionary];
		_whois = [NSMutableDictionary dictionary];
		_channelList = [NSMutableArray array];
		_motd = [NSMutableArray array];
		_sendQueue = [NSMutableArray array];
		_tokens = _configuration.floodBurst;
		_recentMsgids = [NSMutableOrderedSet orderedSet];
		_historyCutoffs = [NSMutableDictionary dictionary];
		_pendingEchoes = [NSMutableArray array];
		_ctcpReplyTimes = [NSMutableArray array];
		_historyRequested = [NSMutableSet set];
		_historyPageStart = [NSMutableDictionary dictionary];
		_historyPages = [NSMutableDictionary dictionary];
	}
	return self;
}

- (void)dealloc
{
	[self cancelTimers];
}

#pragma mark - Accessors

- (NSSet<NSString *> *)enabledCapabilities { return [_enabledCaps copy]; }
- (NSDictionary<NSString *, NSString *> *)isupport { return [_isupport copy]; }
- (NSDictionary<NSString *, FDIRCChannel *> *)channels { return [_channels copy]; }
- (NSString *)prefixCharacters { return _prefixChars; }
- (NSString *)prefixModes { return _prefixModes; }
- (nullable NSString *)networkName { return _isupport[@"NETWORK"]; }
- (BOOL)hasCapability:(NSString *)capability { return [_enabledCaps containsObject:capability]; }

- (BOOL)isChannelName:(NSString *)name
{
	if (name.length == 0) return NO;
	unichar first = [name characterAtIndex:0];
	return [_chanTypes rangeOfString:[NSString stringWithCharacters:&first length:1]].location != NSNotFound;
}

- (NSString *)foldCase:(NSString *)name
{
	NSMutableString *folded = [name mutableCopy];
	NSUInteger length = folded.length;
	BOOL rfc1459 = [_caseMapping isEqualToString:@"rfc1459"] || [_caseMapping isEqualToString:@"rfc1459-strict"];
	BOOL strict = [_caseMapping isEqualToString:@"rfc1459-strict"];
	unichar *buffer = malloc(sizeof(unichar) * MAX(length, 1));
	[folded getCharacters:buffer range:NSMakeRange(0, length)];
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = buffer[i];
		if (c >= 'A' && c <= 'Z') buffer[i] = c + 32;
		else if (rfc1459 && c == '[') buffer[i] = '{';
		else if (rfc1459 && c == ']') buffer[i] = '}';
		else if (rfc1459 && c == '\\') buffer[i] = '|';
		else if (rfc1459 && !strict && c == '~') buffer[i] = '^';
	}
	NSString *result = [NSString stringWithCharacters:buffer length:length];
	free(buffer);
	return result;
}

- (BOOL)name:(NSString *)a isEqualToName:(NSString *)b
{
	if (!a || !b) return NO;
	return [[self foldCase:a] isEqualToString:[self foldCase:b]];
}

- (nullable FDIRCChannel *)channelNamed:(NSString *)name
{
	return _channels[[self foldCase:name]];
}

- (BOOL)isOwnNick:(NSString *)nick
{
	return [self name:nick isEqualToName:self.nickname];
}

#pragma mark - Connecting

- (void)connect
{
	FDIRCConnection *connection = [[FDIRCConnection alloc] initWithHost:self.configuration.host
	                                                               port:self.configuration.port
	                                                             useTLS:self.configuration.useTLS
	                                                 pinnedFingerprints:self.configuration.pinnedFingerprints
	                                                              queue:dispatch_get_main_queue()];
	connection.clientIdentity = self.configuration.clientIdentity;
	connection.delegate = self;
	self.connection = connection;
	[connection open];
}

- (void)disconnectWithMessage:(nullable NSString *)message
{
	_quitting = YES;
	if (self.connected) {
		// Lines still waiting for the flood limit go out first: they were typed before the quit.
		for (NSString *line in _sendQueue) [self sendImmediately:line];
		[_sendQueue removeAllObjects];
		[self sendImmediately:[FDIRCMessage messageWithCommand:@"QUIT" params:@[message ?: @"Fadim"]].line];
		// Give the QUIT a moment to leave before the socket closes.
		__weak FDIRCSession *weakSelf = self;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			[weakSelf closeWithError:nil];
		});
	} else {
		[self closeWithError:nil];
	}
}

- (void)closeWithError:(nullable NSError *)error
{
	if (_closed) return;
	_closed = YES;
	[self cancelTimers];
	[self.connection close];
	self.connection.delegate = nil;
	self.connected = NO;
	self.registered = NO;
	for (FDIRCChannel *channel in _channels.allValues) channel.joined = NO;
	[self.delegate session:self didDisconnectWithError:error];
}

- (void)cancelTimers
{
	for (dispatch_source_t timer in @[_sendTimer ?: (id)[NSNull null], _keepaliveTimer ?: (id)[NSNull null],
	                                  _registrationTimer ?: (id)[NSNull null], _capabilityTimer ?: (id)[NSNull null],
	                                  _readyTimer ?: (id)[NSNull null]]) {
		if ((id)timer != [NSNull null]) dispatch_source_cancel(timer);
	}
	_sendTimer = nil;
	_keepaliveTimer = nil;
	_registrationTimer = nil;
	_capabilityTimer = nil;
	_readyTimer = nil;
}

- (dispatch_source_t)timerAfter:(NSTimeInterval)delay repeating:(NSTimeInterval)interval handler:(void (^)(FDIRCSession *session))handler
{
	__weak FDIRCSession *weakSelf = self;
	dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
	                          interval > 0 ? (uint64_t)(interval * NSEC_PER_SEC) : DISPATCH_TIME_FOREVER,
	                          (uint64_t)(0.1 * NSEC_PER_SEC));
	dispatch_source_set_event_handler(timer, ^{
		FDIRCSession *strongSelf = weakSelf;
		if (strongSelf) handler(strongSelf);
	});
	dispatch_resume(timer);
	return timer;
}

- (NSError *)errorWithCode:(FDIRCSessionErrorCode)code description:(NSString *)description
{
	return [NSError errorWithDomain:FDIRCSessionErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: description}];
}

#pragma mark - FDIRCConnectionDelegate

- (void)connectionDidOpen:(FDIRCConnection *)connection
{
	self.connected = YES;
	_lastReceived = CFAbsoluteTimeGetCurrent();

	_registrationTimer = [self timerAfter:FDRegistrationTimeout repeating:0 handler:^(FDIRCSession *session) {
		if (!session.registered) {
			[session closeWithError:[session errorWithCode:FDIRCSessionErrorRegistrationTimedOut
			                                   description:@"The server did not finish registration in time."]];
		}
	}];
	_keepaliveTimer = [self timerAfter:15 repeating:15 handler:^(FDIRCSession *session) {
		[session checkKeepalive];
	}];

	FDIRCAuthenticationMode mode = self.configuration.authenticationMode;
	if (mode == FDIRCAuthenticationServerPassword && self.configuration.password.length) {
		[self sendImmediately:[FDIRCMessage messageWithCommand:@"PASS" params:@[self.configuration.password]].line];
	}
	[self sendImmediately:@"CAP LS 302"];
	// Servers without CAP never answer it; carry on with registration after a short wait.
	_capabilityTimer = [self timerAfter:FDCapabilityWait repeating:0 handler:^(FDIRCSession *session) {
		[session finishCapabilityListing];
	}];
}

- (void)connection:(FDIRCConnection *)connection didReceiveLine:(NSData *)data
{
	_handlingReceivedLines = YES;
	_lastReceived = CFAbsoluteTimeGetCurrent();
	_pingOutstanding = NO;
	NSString *line = [self decode:data];
	if (!line) return;
	[self handleLine:line];
}

- (void)connectionDidReceiveLines:(FDIRCConnection *)connection
{
	if (!_handlingReceivedLines) return;
	_handlingReceivedLines = NO;
	id<FDIRCSessionDelegate> delegate = self.delegate;
	if ([delegate respondsToSelector:@selector(sessionDidHandleReceivedLines:)]) [delegate sessionDidHandleReceivedLines:self];
}

- (void)connection:(FDIRCConnection *)connection didCloseWithError:(nullable NSError *)error
{
	if (_quitting && !error) {
		[self closeWithError:nil];
		return;
	}
	[self closeWithError:error ?: [NSError errorWithDomain:FDIRCConnectionErrorDomain
	                                                  code:FDIRCConnectionErrorClosedByServer
	                                              userInfo:@{NSLocalizedDescriptionKey: @"The server closed the connection."}]];
}

- (nullable NSString *)decode:(NSData *)data
{
	NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	if (!line) {
		NSStringEncoding fallback = self.configuration.encoding;
		if (fallback == NSUTF8StringEncoding) fallback = NSWindowsCP1252StringEncoding;
		line = [[NSString alloc] initWithData:data encoding:fallback];
	}
	if (!line) line = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
	return line;
}

- (void)checkKeepalive
{
	CFAbsoluteTime idle = CFAbsoluteTimeGetCurrent() - _lastReceived;
	if (_pingOutstanding && idle > FDPingAfterIdle + FDPingTimeout) {
		[self closeWithError:[self errorWithCode:FDIRCSessionErrorPingTimedOut description:@"The server stopped responding."]];
	} else if (!_pingOutstanding && idle > FDPingAfterIdle && self.connected) {
		_pingOutstanding = YES;
		[self sendImmediately:[NSString stringWithFormat:@"PING :fadim-%.0f", CFAbsoluteTimeGetCurrent()]];
	}
}

#pragma mark - Sending

- (void)logLine:(NSString *)line outgoing:(BOOL)outgoing
{
	if (![self.delegate respondsToSelector:@selector(session:logLine:outgoing:)]) return;
	[self.delegate session:self logLine:FDIRCLineHidingSecrets(line) outgoing:outgoing];
}

- (NSData *)encodeLine:(NSString *)line
{
	NSData *data = [line dataUsingEncoding:self.configuration.encoding allowLossyConversion:YES];
	return data ?: [line dataUsingEncoding:NSUTF8StringEncoding];
}

- (void)sendImmediately:(NSString *)line
{
	[self logLine:line outgoing:YES];
	[self.connection sendLineData:[self encodeLine:line]];
}

- (void)sendLine:(NSString *)line
{
	// A line break inside would let text run on as a second command.
	line = [[line stringByReplacingOccurrencesOfString:@"\r" withString:@""] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
	[_sendQueue addObject:line];
	[self drainSendQueue];
}

- (void)sendCommand:(NSString *)command params:(NSArray<NSString *> *)params
{
	[self sendCommand:command params:params tags:nil];
}

- (void)sendCommand:(NSString *)command params:(NSArray<NSString *> *)params tags:(nullable NSDictionary<NSString *, NSString *> *)tags
{
	FDIRCMessage *message = [FDIRCMessage messageWithCommand:command params:params];
	if (tags.count && [self hasCapability:@"message-tags"]) message.tags = tags;
	[self sendLine:message.line];
}

- (void)drainSendQueue
{
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	double burst = MAX(1, self.configuration.floodBurst);
	double interval = MAX(0.05, self.configuration.floodInterval);
	if (_lastRefill > 0) _tokens = MIN(burst, _tokens + (now - _lastRefill) / interval);
	_lastRefill = now;

	while (_sendQueue.count && _tokens >= 1) {
		NSString *line = _sendQueue.firstObject;
		[_sendQueue removeObjectAtIndex:0];
		_tokens -= 1;
		[self sendImmediately:line];
	}
	if (_sendQueue.count && !_sendTimer) {
		_sendTimer = [self timerAfter:interval repeating:0 handler:^(FDIRCSession *session) {
			session->_sendTimer = nil;
			[session drainSendQueue];
		}];
	}
}

- (NSUInteger)byteLength:(NSString *)string
{
	return [string lengthOfBytesUsingEncoding:self.configuration.encoding] ?: [string lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

/// Split text into pieces that fit one PRIVMSG to target.
- (NSArray<NSString *> *)splitText:(NSString *)text forCommand:(NSString *)command target:(NSString *)target
{
	// What the server prepends when relaying: ":nick!user@host COMMAND target :" plus CR LF.
	NSUInteger prefix = 1 + [self byteLength:self.nickname] + 1 + 10 + 1 + 63 + 1;
	NSUInteger overhead = prefix + [self byteLength:command] + 1 + [self byteLength:target] + 2 + 2;
	NSUInteger limit = (overhead < 512 - 32) ? 512 - overhead : 32;

	NSMutableArray *pieces = [NSMutableArray array];
	NSString *rest = text;
	while ([self byteLength:rest] > limit) {
		// Take as many whole characters as fit, then back up to the last space if there is a reasonable one.
		__block NSUInteger cut = 0;
		__block NSUInteger bytes = 0;
		[rest enumerateSubstringsInRange:NSMakeRange(0, rest.length)
		                         options:NSStringEnumerationByComposedCharacterSequences
		                      usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
			NSUInteger size = [self byteLength:substring];
			if (bytes + size > limit) { *stop = YES; return; }
			bytes += size;
			cut = NSMaxRange(range);
		}];
		if (cut == 0) cut = [rest rangeOfComposedCharacterSequenceAtIndex:0].length;
		NSRange space = [rest rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, cut)];
		NSUInteger split = (space.location != NSNotFound && space.location > cut / 2) ? space.location : cut;
		[pieces addObject:[rest substringToIndex:split]];
		rest = [rest substringFromIndex:split];
		if ([rest hasPrefix:@" "]) rest = [rest substringFromIndex:1];
	}
	if (rest.length || pieces.count == 0) [pieces addObject:rest];
	return pieces;
}

- (void)sendMessage:(NSString *)text to:(NSString *)target action:(BOOL)action notice:(BOOL)notice
{
	NSString *command = notice ? @"NOTICE" : @"PRIVMSG";
	NSArray<NSString *> *lines = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] componentsSeparatedByString:@"\n"];
	NSMutableArray<NSString *> *bodies = [NSMutableArray array];
	for (NSString *line in lines) {
		if (line.length == 0 && lines.count > 1) continue;
		if (action) {
			for (NSString *piece in [self splitText:line forCommand:command target:[target stringByAppendingString:@"\001ACTION \001"]]) {
				[bodies addObject:[NSString stringWithFormat:@"\001ACTION %@\001", piece]];
			}
		} else {
			[bodies addObjectsFromArray:[self splitText:line forCommand:command target:target]];
		}
	}

	BOOL multiline = !action && !notice && bodies.count > 1 && [self hasCapability:@"draft/multiline"] && [self hasCapability:@"batch"] && [self multilineFits:bodies];
	if (multiline) {
		NSString *reference = [NSString stringWithFormat:@"ml%u", arc4random_uniform(1000000)];
		[self sendLine:[FDIRCMessage messageWithCommand:@"BATCH" params:@[[@"+" stringByAppendingString:reference], @"draft/multiline", target]].line];
		for (NSString *body in bodies) {
			FDIRCMessage *message = [FDIRCMessage messageWithCommand:command params:@[target, body]];
			message.tags = @{@"batch": reference};
			[self sendLine:message.line];
		}
		[self sendLine:[FDIRCMessage messageWithCommand:@"BATCH" params:@[[@"-" stringByAppendingString:reference]]].line];
		if ([self hasCapability:@"echo-message"]) [self rememberEcho:[bodies componentsJoinedByString:@"\n"] to:target];
		return;
	}

	for (NSString *body in bodies) {
		[self sendLine:[FDIRCMessage messageWithCommand:command params:@[target, body]].line];
		if ([self hasCapability:@"echo-message"]) [self rememberEcho:body to:target];
	}
}

- (BOOL)multilineFits:(NSArray<NSString *> *)bodies
{
	NSDictionary *limits = [self capabilityValues:@"draft/multiline"];
	NSUInteger maxLines = [limits[@"max-lines"] integerValue] ?: 100;
	NSUInteger maxBytes = [limits[@"max-bytes"] integerValue] ?: 4096;
	NSUInteger bytes = 0;
	for (NSString *body in bodies) bytes += [self byteLength:body] + 1;
	return bodies.count <= maxLines && bytes <= maxBytes;
}

- (NSDictionary<NSString *, NSString *> *)capabilityValues:(NSString *)capability
{
	NSMutableDictionary *values = [NSMutableDictionary dictionary];
	for (NSString *item in [_availableCaps[capability] componentsSeparatedByString:@","]) {
		NSRange equals = [item rangeOfString:@"="];
		if (equals.location == NSNotFound) values[item] = @"";
		else values[[item substringToIndex:equals.location]] = [item substringFromIndex:equals.location + 1];
	}
	return values;
}

- (void)rememberEcho:(NSString *)text to:(NSString *)target
{
	[_pendingEchoes addObject:[NSString stringWithFormat:@"%@\n%@", [self foldCase:target], text]];
	if (_pendingEchoes.count > 50) [_pendingEchoes removeObjectAtIndex:0];
}

- (BOOL)consumeEcho:(NSString *)text to:(NSString *)target
{
	NSUInteger index = [_pendingEchoes indexOfObject:[NSString stringWithFormat:@"%@\n%@", [self foldCase:target], text]];
	if (index == NSNotFound) return NO;
	[_pendingEchoes removeObjectAtIndex:index];
	return YES;
}

- (void)sendCTCP:(NSString *)command argument:(nullable NSString *)argument to:(NSString *)target
{
	NSString *body = argument.length ? [NSString stringWithFormat:@"\001%@ %@\001", command.uppercaseString, argument]
	                                 : [NSString stringWithFormat:@"\001%@\001", command.uppercaseString];
	[self sendCommand:@"PRIVMSG" params:@[target, body]];
}

- (void)joinChannel:(NSString *)channel key:(nullable NSString *)key
{
	FDIRCChannel *state = [self channelNamed:channel];
	if (state && key.length) state.key = key;
	// After a reconnect the connect commands and the open chats can both ask for the same channel.
	// A server that never answers a JOIN does not hold the channel back for long.
	NSString *folded = [self foldCase:channel];
	NSDate *sent = _joinsSent[folded];
	if (sent && -sent.timeIntervalSinceNow < 10) return;
	_joinsSent[folded] = [NSDate date];
	[self sendCommand:@"JOIN" params:key.length ? @[channel, key] : @[channel]];
}

- (void)partChannel:(NSString *)channel reason:(nullable NSString *)reason
{
	[self sendCommand:@"PART" params:reason.length ? @[channel, reason] : @[channel]];
}

- (void)setTopic:(NSString *)topic forChannel:(NSString *)channel
{
	[self sendCommand:@"TOPIC" params:@[channel, topic]];
}

- (void)setAway:(nullable NSString *)message
{
	if (message.length) [self sendCommand:@"AWAY" params:@[message]];
	else [self sendCommand:@"AWAY" params:@[]];
}

- (void)changeNick:(NSString *)nick
{
	[self sendCommand:@"NICK" params:@[nick]];
}

- (void)whois:(NSString *)nick
{
	[self sendCommand:@"WHOIS" params:@[nick, nick]];
}

- (void)requestMOTD
{
	_motdRequested = YES;
	[self sendCommand:@"MOTD" params:@[]];
}

- (void)requestChannelList:(nullable NSString *)filter
{
	[_channelList removeAllObjects];
	[self sendCommand:@"LIST" params:filter.length ? @[filter] : @[]];
}

- (void)markRead:(NSString *)target date:(NSDate *)date
{
	if (![self hasCapability:@"draft/read-marker"]) return;
	[self sendCommand:@"MARKREAD" params:@[target, [@"timestamp=" stringByAppendingString:[FDIRCMessage serverTimeFromDate:date]]]];
}

- (void)sendTyping:(NSString *)state to:(NSString *)target
{
	if (![self hasCapability:@"message-tags"]) return;
	[self sendCommand:@"TAGMSG" params:@[target] tags:@{@"+typing": state}];
}

- (void)monitorNicks:(NSArray<NSString *> *)nicks
{
	if (!nicks.count) return;
	// The server says it has MONITOR (ISUPPORT) only after the welcome; wait for the end of the MOTD.
	if (!_ready) {
		[_monitorWhenReady addObjectsFromArray:nicks];
		return;
	}
	if (!_isupport[@"MONITOR"]) return;
	[self sendCommand:@"MONITOR" params:@[@"+", [nicks componentsJoinedByString:@","]]];
}

- (void)unmonitorNicks:(NSArray<NSString *> *)nicks
{
	[_monitorWhenReady removeObjectsInArray:nicks];
	if (!nicks.count || !_isupport[@"MONITOR"]) return;
	[self sendCommand:@"MONITOR" params:@[@"-", [nicks componentsJoinedByString:@","]]];
}

#pragma mark - Registration and capabilities

- (BOOL)wantsSASL
{
	FDIRCAuthenticationMode mode = self.configuration.authenticationMode;
	if (mode == FDIRCAuthenticationSASLExternal) return YES;
	if (mode == FDIRCAuthenticationSASLPlain) return YES;
	return mode == FDIRCAuthenticationAutomatic && self.configuration.password.length > 0;
}

- (NSString *)saslMechanism
{
	return (self.configuration.authenticationMode == FDIRCAuthenticationSASLExternal) ? @"EXTERNAL" : @"PLAIN";
}

- (BOOL)serverOffersMechanism:(NSString *)mechanism
{
	NSString *value = _availableCaps[@"sasl"];
	if (!value) return NO;
	// "sasl" without a value means the mechanism list is not advertised; try and let the server refuse.
	if (value.length == 0) return YES;
	return [[value.uppercaseString componentsSeparatedByString:@","] containsObject:mechanism];
}

- (void)finishCapabilityListing
{
	if (_capLSDone) return;
	_capLSDone = YES;
	if (_capabilityTimer) { dispatch_source_cancel(_capabilityTimer); _capabilityTimer = nil; }

	FDIRCAuthenticationMode mode = self.configuration.authenticationMode;
	_usingSASL = [self wantsSASL] && [self serverOffersMechanism:[self saslMechanism]];

	if (!_usingSASL && (mode == FDIRCAuthenticationSASLPlain || mode == FDIRCAuthenticationSASLExternal)) {
		// The user asked for SASL; sending the password any other way could expose it.
		[self closeWithError:[self errorWithCode:FDIRCSessionErrorSASLUnavailable
		                             description:@"The server does not offer the SASL authentication this account requires."]];
		return;
	}
	if (!_usingSASL && mode == FDIRCAuthenticationAutomatic && self.configuration.password.length) {
		[self sendImmediately:[FDIRCMessage messageWithCommand:@"PASS" params:@[self.configuration.password]].line];
	}
	[self sendRegistration];

	NSMutableArray *request = [NSMutableArray array];
	for (NSString *capability in FDWantedCapabilities()) {
		if (_availableCaps[capability]) [request addObject:capability];
	}
	// Prefer the ratified name when the server offers both.
	if ([request containsObject:@"chathistory"]) [request removeObject:@"draft/chathistory"];
	if (_usingSASL) [request addObject:@"sasl"];

	if (request.count) {
		[self requestCapabilities:request];
	} else {
		[self endCapabilityNegotiation];
	}
}

- (void)requestCapabilities:(NSArray<NSString *> *)capabilities
{
	// Keep each CAP REQ well under the line limit.
	NSMutableArray *chunk = [NSMutableArray array];
	NSUInteger length = 0;
	for (NSString *capability in capabilities) {
		if (length + capability.length + 1 > 400 && chunk.count) {
			[self sendImmediately:[FDIRCMessage messageWithCommand:@"CAP" params:@[@"REQ", [chunk componentsJoinedByString:@" "]]].line];
			[chunk removeAllObjects];
			length = 0;
		}
		[chunk addObject:capability];
		[_requestedCaps addObject:capability];
		length += capability.length + 1;
	}
	if (chunk.count) {
		[self sendImmediately:[FDIRCMessage messageWithCommand:@"CAP" params:@[@"REQ", [chunk componentsJoinedByString:@" "]]].line];
	}
}

- (void)sendRegistration
{
	if (_sentRegistration) return;
	_sentRegistration = YES;
	[self sendImmediately:[FDIRCMessage messageWithCommand:@"NICK" params:@[self.nickname]].line];
	NSString *username = self.configuration.username.length ? self.configuration.username : self.nickname;
	NSString *realname = self.configuration.realname.length ? self.configuration.realname : self.nickname;
	[self sendImmediately:[FDIRCMessage messageWithCommand:@"USER" params:@[username, @"0", @"*", realname]].line];
}

- (void)endCapabilityNegotiation
{
	if (_capEnded) return;
	if (_requestedCaps.count) return;
	if (_saslState == FDSASLInProgress) return;
	_capEnded = YES;
	[self sendImmediately:@"CAP END"];
}

/// Follows a server's sts advertisement; YES when the connection was closed to reconnect over TLS.
- (BOOL)handleSTS:(NSString *)value
{
	BOOL secure = self.configuration.useTLS;
	FDIRCSTSAdvertisement *advertisement = [FDIRCSTSAdvertisement advertisementWithValue:value secure:secure];
	if (!advertisement) return NO;
	if (!secure) {
		// Close before anything else is sent: no registration, password or SASL over plaintext.
		[self closeWithError:[NSError errorWithDomain:FDIRCSessionErrorDomain code:FDIRCSessionErrorSecureConnectionRequired
		                                     userInfo:@{NSLocalizedDescriptionKey: @"The server requires a secure connection; reconnecting with TLS.",
		                                                FDIRCSessionSecurePortKey: @(advertisement.port)}]];
		return YES;
	}
	_secureConnectionDuration = @(advertisement.duration);
	id<FDIRCSessionDelegate> delegate = self.delegate;
	if ([delegate respondsToSelector:@selector(session:requiresSecureConnectionsFor:)])
		[delegate session:self requiresSecureConnectionsFor:advertisement.duration];
	return NO;
}

- (void)handleCap:(FDIRCMessage *)message
{
	NSString *subcommand = [[message paramAtIndex:1] uppercaseString];
	NSString *list = message.lastParam ?: @"";
	BOOL more = message.params.count >= 4 && [[message paramAtIndex:2] isEqualToString:@"*"];

	if ([subcommand isEqualToString:@"LS"] || [subcommand isEqualToString:@"NEW"]) {
		NSMutableArray *added = [NSMutableArray array];
		for (NSString *item in [list componentsSeparatedByString:@" "]) {
			if (item.length == 0) continue;
			NSRange equals = [item rangeOfString:@"="];
			NSString *name = (equals.location == NSNotFound) ? item : [item substringToIndex:equals.location];
			NSString *value = (equals.location == NSNotFound) ? @"" : [item substringFromIndex:equals.location + 1];
			_availableCaps[name] = value;
			[added addObject:name];
			if ([name isEqualToString:@"sts"] && [self handleSTS:value]) return;
		}
		if ([subcommand isEqualToString:@"LS"] && !more) {
			[self finishCapabilityListing];
		} else if ([subcommand isEqualToString:@"NEW"] && _capLSDone) {
			NSMutableArray *request = [NSMutableArray array];
			for (NSString *name in added) {
				if ([FDWantedCapabilities() containsObject:name] && ![_enabledCaps containsObject:name]) [request addObject:name];
			}
			if (request.count) [self requestCapabilities:request];
		}
	} else if ([subcommand isEqualToString:@"ACK"]) {
		for (NSString *item in [list componentsSeparatedByString:@" "]) {
			if (item.length == 0) continue;
			if ([item hasPrefix:@"-"]) {
				[_enabledCaps removeObject:[item substringFromIndex:1]];
				[_requestedCaps removeObject:[item substringFromIndex:1]];
			} else {
				[_enabledCaps addObject:item];
				[_requestedCaps removeObject:item];
			}
		}
		if ([_enabledCaps containsObject:@"sasl"] && _usingSASL && _saslState == FDSASLIdle) {
			_saslState = FDSASLInProgress;
			[self sendImmediately:[@"AUTHENTICATE " stringByAppendingString:[self saslMechanism]]];
		}
		[self endCapabilityNegotiation];
	} else if ([subcommand isEqualToString:@"NAK"]) {
		for (NSString *item in [list componentsSeparatedByString:@" "]) [_requestedCaps removeObject:item];
		if ([list rangeOfString:@"sasl"].location != NSNotFound && _usingSASL) {
			[self saslFailed:@"The server refused SASL."];
			return;
		}
		[self endCapabilityNegotiation];
	} else if ([subcommand isEqualToString:@"DEL"]) {
		for (NSString *item in [list componentsSeparatedByString:@" "]) {
			[_enabledCaps removeObject:item];
			[_availableCaps removeObjectForKey:item];
		}
	}
}

- (void)handleAuthenticate:(FDIRCMessage *)message
{
	if (_saslState != FDSASLInProgress) return;
	if (![[message paramAtIndex:0] isEqualToString:@"+"]) return;

	NSData *payload;
	if ([[self saslMechanism] isEqualToString:@"EXTERNAL"]) {
		payload = [NSData data];
	} else {
		NSString *authcid = self.configuration.saslUsername.length ? self.configuration.saslUsername : self.configuration.nickname;
		NSMutableData *plain = [NSMutableData data];
		[plain appendData:[authcid dataUsingEncoding:NSUTF8StringEncoding]]; // authzid
		[plain appendBytes:"\0" length:1];
		[plain appendData:[authcid dataUsingEncoding:NSUTF8StringEncoding]];
		[plain appendBytes:"\0" length:1];
		[plain appendData:[self.configuration.password ?: @"" dataUsingEncoding:NSUTF8StringEncoding]];
		payload = plain;
	}
	NSString *encoded = [payload base64EncodedStringWithOptions:0];
	if (encoded.length == 0) {
		[self sendImmediately:@"AUTHENTICATE +"];
		return;
	}
	NSUInteger offset = 0;
	while (offset < encoded.length) {
		NSUInteger size = MIN(400, encoded.length - offset);
		[self sendImmediately:[@"AUTHENTICATE " stringByAppendingString:[encoded substringWithRange:NSMakeRange(offset, size)]]];
		offset += size;
	}
	if (encoded.length % 400 == 0) [self sendImmediately:@"AUTHENTICATE +"];
}

- (void)saslFailed:(NSString *)reason
{
	_saslState = FDSASLDone;
	[self closeWithError:[self errorWithCode:FDIRCSessionErrorAuthenticationFailed description:reason]];
}

- (void)saslSucceeded
{
	_saslState = FDSASLDone;
	[self endCapabilityNegotiation];
}

- (NSString *)nextNickAfterCollision
{
	_nickAttempt++;
	NSString *base = self.configuration.nickname;
	if (_nickAttempt <= 2) return [base stringByAppendingString:[@"" stringByPaddingToLength:_nickAttempt withString:@"_" startingAtIndex:0]];
	return [NSString stringWithFormat:@"%@%u", [base substringToIndex:MIN(base.length, (NSUInteger)12)], arc4random_uniform(1000)];
}

- (void)didRegister:(FDIRCMessage *)message
{
	self.registered = YES;
	_registeredAt = [NSDate date];
	if (_registrationTimer) { dispatch_source_cancel(_registrationTimer); _registrationTimer = nil; }
	NSString *nick = [message paramAtIndex:0];
	if (nick.length) self.nickname = nick;
	self.serverName = message.source;
	[self.delegate sessionDidRegister:self];
	_readyTimer = [self timerAfter:FDReadyWait repeating:0 handler:^(FDIRCSession *session) {
		[session becomeReady];
	}];
}

- (void)becomeReady
{
	if (_ready) return;
	_ready = YES;
	if (_readyTimer) { dispatch_source_cancel(_readyTimer); _readyTimer = nil; }
	if (_monitorWhenReady.count) {
		NSArray *nicks = [_monitorWhenReady.array copy]; // the array is a live view of the set
		[_monitorWhenReady removeAllObjects];
		[self monitorNicks:nicks];
	}
	[self.delegate sessionIsReady:self];
	[self requestPrivateHistory];
	// chathistory already fetches what was missed per conversation; asking ZNC too would replay it twice.
	if ([self hasCapability:@"znc.in/playback"] && ![self chathistoryCapability]) {
		NSDate *since = [self lastSeenForConversation:@"*"];
		[self sendCommand:@"PRIVMSG" params:@[@"*playback", [NSString stringWithFormat:@"PLAY * %.3f", since.timeIntervalSince1970]]];
	}
}

#pragma mark - History

- (nullable NSString *)chathistoryCapability
{
	if ([self hasCapability:@"chathistory"]) return @"chathistory";
	if ([self hasCapability:@"draft/chathistory"]) return @"draft/chathistory";
	return nil;
}

- (nullable NSDate *)lastSeenForConversation:(NSString *)conversation
{
	if ([self.delegate respondsToSelector:@selector(session:lastSeenDateForConversation:)]) {
		return [self.delegate session:self lastSeenDateForConversation:conversation];
	}
	return nil;
}

- (nullable NSSet<NSString *> *)lastSeenMessageIDsForConversation:(NSString *)conversation
{
	if ([self.delegate respondsToSelector:@selector(session:lastSeenMessageIDsForConversation:)]) {
		return [self.delegate session:self lastSeenMessageIDsForConversation:conversation];
	}
	return nil;
}

- (NSUInteger)historyLimit
{
	NSInteger limit = [_isupport[@"CHATHISTORY"] integerValue];
	return (limit > 0 && limit < 100) ? (NSUInteger)limit : 100;
}

- (void)requestHistoryForConversation:(NSString *)conversation
{
	if (![self chathistoryCapability] || ![self hasCapability:@"batch"]) return;
	NSString *key = [self foldCase:conversation];
	if ([_historyRequested containsObject:key]) return;
	[_historyRequested addObject:key];
	NSDate *since = [self lastSeenForConversation:conversation];
	NSString *limit = [NSString stringWithFormat:@"%lu", (unsigned long)[self historyLimit]];
	// AFTER leaves out the reference time itself. When the account knows which messages it showed at that
	// time, start a millisecond earlier and let isDuplicate: skip just those.
	if (since && [self lastSeenMessageIDsForConversation:conversation].count) since = [since dateByAddingTimeInterval:-0.001];
	if (since) {
		_historyPageStart[key] = since;
		_historyPages[key] = @1;
		[self sendCommand:@"CHATHISTORY" params:@[@"AFTER", conversation, [@"timestamp=" stringByAppendingString:[FDIRCMessage serverTimeFromDate:since]], limit]];
	} else {
		[self sendCommand:@"CHATHISTORY" params:@[@"LATEST", conversation, @"*", @"50"]];
	}
}

/// A page of missed history as long as the limit may not hold all of it: ask for what follows its last
/// message, until a page comes back short. Without this, everything past the first page was never shown.
- (void)continueHistoryAfterBatch:(FDIRCBatch *)batch
{
	NSString *target = batch.params.firstObject;
	NSString *key = target ? [self foldCase:target] : nil;
	NSDate *start = key ? _historyPageStart[key] : nil;
	if (!start) return;
	NSUInteger pages = _historyPages[key].unsignedIntegerValue;
	if (batch.count < [self historyLimit] || !batch.lastTime || [batch.lastTime compare:start] != NSOrderedDescending ||
	    pages >= FDHistoryPageLimit) {
		[_historyPageStart removeObjectForKey:key];
		[_historyPages removeObjectForKey:key];
		return;
	}
	_historyPageStart[key] = batch.lastTime;
	_historyPages[key] = @(pages + 1);
	// A millisecond before the last message, so others sharing its time come too; isDuplicate: skips what was shown.
	NSDate *from = [batch.lastTime dateByAddingTimeInterval:-0.001];
	[self sendCommand:@"CHATHISTORY" params:@[@"AFTER", target, [@"timestamp=" stringByAppendingString:[FDIRCMessage serverTimeFromDate:from]],
	                                          [NSString stringWithFormat:@"%lu", (unsigned long)[self historyLimit]]]];
}

- (void)requestPrivateHistory
{
	if (![self chathistoryCapability] || ![self hasCapability:@"batch"]) return;
	NSDate *since = [self lastSeenForConversation:@"*"] ?: [NSDate dateWithTimeIntervalSinceNow:-7 * 24 * 3600];
	[self sendCommand:@"CHATHISTORY" params:@[@"TARGETS", [@"timestamp=" stringByAppendingString:[FDIRCMessage serverTimeFromDate:since]],
	                                          [@"timestamp=" stringByAppendingString:[FDIRCMessage serverTimeFromDate:[NSDate date]]], @"50"]];
}

/// YES when the message belongs to a replayed-history batch, directly or through a parent batch.
- (BOOL)isHistoryMessage:(FDIRCMessage *)message
{
	NSString *reference = message.tags[@"batch"];
	while (reference) {
		FDIRCBatch *batch = _batches[reference];
		if (!batch) break;
		if ([batch.type isEqualToString:@"chathistory"] || [batch.type isEqualToString:@"znc.in/playback"] ||
		    [batch.type isEqualToString:@"draft/chathistory"]) return YES;
		reference = batch.parent;
	}
	// Bouncers without batch support replay their buffer right after registration with old timestamps.
	NSDate *time = message.serverTime;
	if (time && _registeredAt && -[_registeredAt timeIntervalSinceNow] < 120 && [time compare:[_registeredAt dateByAddingTimeInterval:-5]] == NSOrderedAscending) {
		return YES;
	}
	return NO;
}

- (BOOL)isDuplicate:(FDIRCChatMessage *)message
{
	if (message.msgid.length) {
		if ([_recentMsgids containsObject:message.msgid]) return YES;
		[_recentMsgids addObject:message.msgid];
		if (_recentMsgids.count > FDRecentMessageIDs) [_recentMsgids removeObjectAtIndex:0];
	}
	NSString *key = message.conversation.lowercaseString ?: @"";
	if (message.isHistory) {
		id cutoff = _historyCutoffs[key];
		if (!cutoff) {
			NSDate *date = [self lastSeenForConversation:message.conversation];
			cutoff = date ? @[date, [self lastSeenMessageIDsForConversation:message.conversation] ?: [NSSet set]] : [NSNull null];
			_historyCutoffs[key] = cutoff;
		}
		if (cutoff != [NSNull null]) {
			NSComparisonResult order = [message.date compare:cutoff[0]];
			if (order == NSOrderedAscending) return YES;
			// At the last-seen time itself a message is new only when its msgid is known not to have been shown.
			NSSet *shown = cutoff[1];
			if (order == NSOrderedSame && (!shown.count || !message.msgid.length || [shown containsObject:message.msgid])) return YES;
		}
	} else {
		[_historyCutoffs removeObjectForKey:key];
	}
	return NO;
}

#pragma mark - Incoming

- (void)emit:(FDIRCEvent *)event
{
	[self.delegate session:self didReceiveEvent:event];
}

- (FDIRCEvent *)eventOfType:(FDIRCEventType)type
{
	FDIRCEvent *event = [[FDIRCEvent alloc] init];
	event.type = type;
	return event;
}

- (void)handleLine:(NSString *)line
{
	[self logLine:line outgoing:NO];
	FDIRCMessage *message = [FDIRCMessage messageWithLine:line];
	if (!message) return;

	NSString *batchReference = message.tags[@"batch"];
	FDIRCBatch *batch = batchReference ? _batches[batchReference] : nil;
	if ([batch.type isEqualToString:@"chathistory"] || [batch.type isEqualToString:@"draft/chathistory"]) {
		batch.count++;
		if (message.serverTime) batch.lastTime = message.serverTime;
	}
	if (batch && [batch.type isEqualToString:@"draft/multiline"] && ([message.command isEqualToString:@"PRIVMSG"] || [message.command isEqualToString:@"NOTICE"])) {
		[batch.messages addObject:message];
		return;
	}
	[self dispatchMessage:message];
}

- (void)dispatchMessage:(FDIRCMessage *)message
{
	NSString *command = message.command;
	if (command.length == 3 && isdigit([command characterAtIndex:0])) {
		[self handleNumeric:message];
		return;
	}

	static NSDictionary<NSString *, NSString *> *handlers;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		handlers = @{
			@"PING": @"handlePing:", @"PONG": @"handlePong:", @"CAP": @"handleCap:",
			@"AUTHENTICATE": @"handleAuthenticate:", @"PRIVMSG": @"handlePrivmsg:", @"NOTICE": @"handlePrivmsg:",
			@"TAGMSG": @"handleTagmsg:", @"JOIN": @"handleJoin:", @"PART": @"handlePart:", @"KICK": @"handleKick:",
			@"QUIT": @"handleQuit:", @"NICK": @"handleNick:", @"TOPIC": @"handleTopic:", @"MODE": @"handleMode:",
			@"AWAY": @"handleAway:", @"ACCOUNT": @"handleAccount:", @"CHGHOST": @"handleChghost:",
			@"SETNAME": @"handleSetname:", @"INVITE": @"handleInvite:", @"BATCH": @"handleBatch:",
			@"ERROR": @"handleError:", @"MARKREAD": @"handleMarkread:", @"FAIL": @"handleStandardReply:",
			@"WARN": @"handleStandardReply:", @"NOTE": @"handleStandardReply:", @"CHATHISTORY": @"handleChathistoryTarget:",
		};
	});
	NSString *selectorName = handlers[command];
	if (!selectorName) return;
	SEL selector = NSSelectorFromString(selectorName);
	IMP imp = [self methodForSelector:selector];
	((void (*)(id, SEL, FDIRCMessage *))imp)(self, selector, message);
}

- (void)handlePing:(FDIRCMessage *)message
{
	[self sendImmediately:[FDIRCMessage messageWithCommand:@"PONG" params:message.params.count ? @[message.lastParam] : @[]].line];
}

- (void)handlePong:(FDIRCMessage *)message
{
	_pingOutstanding = NO;
}

- (void)handleError:(FDIRCMessage *)message
{
	NSString *text = message.lastParam ?: @"The server closed the connection.";
	if (_quitting) {
		[self closeWithError:nil];
		return;
	}
	FDIRCSessionErrorCode code = FDIRCSessionErrorServerError;
	NSString *lower = text.lowercaseString;
	if ([lower rangeOfString:@"k-lined"].location != NSNotFound || [lower rangeOfString:@"banned"].location != NSNotFound ||
	    [lower rangeOfString:@"g-lined"].location != NSNotFound) code = FDIRCSessionErrorBanned;
	[self closeWithError:[self errorWithCode:code description:text]];
}

- (void)handleStandardReply:(FDIRCMessage *)message
{
	FDIRCEvent *event = [self eventOfType:[message.command isEqualToString:@"FAIL"] ? FDIRCEventError : FDIRCEventInfo];
	event.text = message.lastParam;
	event.numeric = [NSString stringWithFormat:@"%@ %@", [message paramAtIndex:0] ?: @"", [message paramAtIndex:1] ?: @""];
	if ([[message paramAtIndex:0] isEqualToString:@"CHATHISTORY"] && message.params.count >= 4) {
		event.channel = [message paramAtIndex:2];
	}
	[self emit:event];
}

#pragma mark Messages

- (void)handlePrivmsg:(FDIRCMessage *)message
{
	NSString *target = [message paramAtIndex:0];
	NSString *text = message.lastParam ?: @"";
	if (!target || message.params.count < 2) return;
	BOOL notice = [message.command isEqualToString:@"NOTICE"];
	NSString *nick = message.sourceNick ?: self.serverName ?: @"";

	// Server notices: from a server name, or before registration (NOTICE AUTH and friends).
	BOOL fromServer = !message.source || (!message.sourceUser && [nick rangeOfString:@"."].location != NSNotFound);
	if (fromServer || (notice && !self.registered)) {
		FDIRCEvent *event = [self eventOfType:FDIRCEventNotice];
		event.nick = nick;
		event.text = [FDIRCFormatting strippedString:text];
		event.date = message.serverTime ?: [NSDate date];
		event.isHistory = [self isHistoryMessage:message];
		[self emit:event];
		return;
	}

	// ZNC marks the start and end of buffer playback with messages from "***".
	if ([nick isEqualToString:@"***"]) return;

	NSString *statusPrefix = nil;
	NSString *bareTarget = target;
	while (bareTarget.length > 1 && [_prefixChars rangeOfString:[bareTarget substringToIndex:1]].location != NSNotFound &&
	       [self isChannelName:[bareTarget substringFromIndex:1]]) {
		statusPrefix = [(statusPrefix ?: @"") stringByAppendingString:[bareTarget substringToIndex:1]];
		bareTarget = [bareTarget substringFromIndex:1];
	}
	BOOL isChannel = [self isChannelName:bareTarget];
	BOOL own = [self isOwnNick:nick];
	BOOL history = [self isHistoryMessage:message];

	// The echo of our own command to the bouncer's playback module is not a conversation.
	if (own && [bareTarget caseInsensitiveCompare:@"*playback"] == NSOrderedSame) return;

	// CTCP
	if (text.length >= 2 && [text characterAtIndex:0] == 0x01) {
		NSString *inner = [text substringFromIndex:1];
		if ([inner hasSuffix:@"\001"]) inner = [inner substringToIndex:inner.length - 1];
		NSRange space = [inner rangeOfString:@" "];
		NSString *ctcp = (space.location == NSNotFound ? inner : [inner substringToIndex:space.location]).uppercaseString;
		NSString *argument = (space.location == NSNotFound) ? @"" : [inner substringFromIndex:space.location + 1];
		if (![ctcp isEqualToString:@"ACTION"]) {
			if (!own && !history) [self handleCTCP:ctcp argument:argument from:nick reply:notice];
			return;
		}
		text = argument;
		FDIRCChatMessage *chat = [self chatMessageFrom:message nick:nick target:bareTarget channel:isChannel own:own history:history text:text];
		chat.isAction = YES;
		chat.statusPrefix = statusPrefix;
		[self deliver:chat rawText:[NSString stringWithFormat:@"\001ACTION %@\001", argument] target:target];
		return;
	}

	FDIRCChatMessage *chat = [self chatMessageFrom:message nick:nick target:bareTarget channel:isChannel own:own history:history text:text];
	chat.isNotice = notice;
	chat.statusPrefix = statusPrefix;
	[self deliver:chat rawText:text target:target];
}

- (FDIRCChatMessage *)chatMessageFrom:(FDIRCMessage *)message nick:(NSString *)nick target:(NSString *)target channel:(BOOL)isChannel own:(BOOL)own history:(BOOL)history text:(NSString *)text
{
	FDIRCChatMessage *chat = [[FDIRCChatMessage alloc] init];
	chat.nick = nick;
	chat.user = message.sourceUser;
	chat.host = message.sourceHost;
	chat.account = message.tags[@"account"];
	// Our own message to a service, echoed or replayed by a bouncer, is shown and logged without its password.
	chat.text = (own && !isChannel ? FDIRCServicesTextHidingSecrets(target, text) : nil) ?: text;
	chat.date = message.serverTime ?: [NSDate date];
	chat.msgid = message.tags[@"msgid"];
	chat.replyTo = message.tags[@"+draft/reply"] ?: message.tags[@"+reply"];
	chat.isOwn = own;
	chat.isHistory = history;
	chat.isChannel = isChannel;
	// A private message's conversation is the other person: the sender, or the recipient for our own.
	chat.conversation = isChannel ? target : (own ? target : nick);
	return chat;
}

- (void)deliver:(FDIRCChatMessage *)chat rawText:(NSString *)rawText target:(NSString *)target
{
	if (chat.isOwn && !chat.isHistory && [self consumeEcho:rawText to:target]) {
		// Our own message coming back; it is already on screen. Remember its id so a replay is skipped.
		if (chat.msgid.length) [_recentMsgids addObject:chat.msgid];
		return;
	}
	if ([self isDuplicate:chat]) return;
	[self.delegate session:self didReceiveMessage:chat];
}

- (void)handleTagmsg:(FDIRCMessage *)message
{
	NSString *typing = message.tags[@"+typing"] ?: message.tags[@"+draft/typing"];
	NSString *target = [message paramAtIndex:0];
	NSString *nick = message.sourceNick;
	if (!typing || !target || !nick || [self isOwnNick:nick] || [self isHistoryMessage:message]) return;
	FDIRCEvent *event = [self eventOfType:FDIRCEventTyping];
	event.nick = nick;
	event.channel = [self isChannelName:target] ? target : nick;
	event.text = typing;
	[self emit:event];
}

- (BOOL)allowCTCPReply
{
	NSDate *now = [NSDate date];
	while (_ctcpReplyTimes.count && [now timeIntervalSinceDate:_ctcpReplyTimes.firstObject] > 10) [_ctcpReplyTimes removeObjectAtIndex:0];
	if (_ctcpReplyTimes.count >= 3) return NO;
	[_ctcpReplyTimes addObject:now];
	return YES;
}

- (void)handleCTCP:(NSString *)command argument:(NSString *)argument from:(NSString *)nick reply:(BOOL)isReply
{
	if (isReply) {
		FDIRCEvent *event = [self eventOfType:FDIRCEventCTCPReply];
		event.nick = nick;
		event.numeric = command;
		event.text = argument;
		if ([command isEqualToString:@"PING"]) {
			double sent = argument.doubleValue;
			if (sent > 0) event.text = [NSString stringWithFormat:@"%.3f seconds", [NSDate date].timeIntervalSince1970 - sent];
		}
		[self emit:event];
		return;
	}
	if ([command isEqualToString:@"DCC"]) {
		// Direct connections bypass the server, reveal the address and accept files from anyone.
		FDIRCEvent *event = [self eventOfType:FDIRCEventDCCRefused];
		event.nick = nick;
		event.text = argument;
		[self emit:event];
		return;
	}

	FDIRCCTCPReplies allowed = self.configuration.ctcpReplies;
	NSString *answer = nil;
	if ([command isEqualToString:@"PING"] && (allowed & FDIRCCTCPReplyPing)) {
		answer = [argument substringToIndex:MIN(argument.length, (NSUInteger)64)];
	} else if ([command isEqualToString:@"VERSION"] && (allowed & FDIRCCTCPReplyVersion)) {
		answer = self.configuration.versionReply;
	} else if ([command isEqualToString:@"TIME"] && (allowed & FDIRCCTCPReplyTime)) {
		NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
		formatter.dateFormat = @"EEE MMM d HH:mm:ss yyyy";
		formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
		answer = [formatter stringFromDate:[NSDate date]];
	} else if ([command isEqualToString:@"CLIENTINFO"] && (allowed & FDIRCCTCPReplyClientInfo)) {
		NSMutableArray *supported = [NSMutableArray arrayWithObjects:@"ACTION", @"CLIENTINFO", nil];
		if (allowed & FDIRCCTCPReplyPing) [supported addObject:@"PING"];
		if (allowed & FDIRCCTCPReplySource) [supported addObject:@"SOURCE"];
		if (allowed & FDIRCCTCPReplyTime) [supported addObject:@"TIME"];
		if (allowed & FDIRCCTCPReplyVersion) [supported addObject:@"VERSION"];
		answer = [supported componentsJoinedByString:@" "];
	} else if ([command isEqualToString:@"SOURCE"] && (allowed & FDIRCCTCPReplySource)) {
		answer = @"https://github.com/v0id-user/fadim";
	}
	if (answer && [self allowCTCPReply]) {
		[self sendCommand:@"NOTICE" params:@[nick, [NSString stringWithFormat:@"\001%@ %@\001", command, answer]]];
	}
}

#pragma mark Channels and users

- (FDIRCChannel *)ensureChannel:(NSString *)name
{
	NSString *key = [self foldCase:name];
	FDIRCChannel *channel = _channels[key];
	if (!channel) {
		channel = [[FDIRCChannel alloc] init];
		channel.name = name;
		_channels[key] = channel;
	}
	return channel;
}

- (FDIRCMember *)memberInChannel:(FDIRCChannel *)channel nick:(NSString *)nick create:(BOOL)create
{
	NSString *key = [self foldCase:nick];
	FDIRCMember *member = channel.members[key];
	if (!member && create) {
		member = [[FDIRCMember alloc] init];
		member.nick = nick;
		channel.members[key] = member;
	}
	return member;
}

- (NSArray<FDIRCChannel *> *)channelsContainingNick:(NSString *)nick
{
	NSString *key = [self foldCase:nick];
	NSMutableArray *result = [NSMutableArray array];
	for (FDIRCChannel *channel in _channels.allValues) {
		if (channel.joined && channel.members[key]) [result addObject:channel];
	}
	return result;
}

- (void)handleJoin:(FDIRCMessage *)message
{
	NSString *name = [message paramAtIndex:0];
	NSString *nick = message.sourceNick;
	if (!name || !nick) return;
	FDIRCChannel *channel = [self ensureChannel:name];
	BOOL isSelf = [self isOwnNick:nick];
	if (isSelf) {
		[_joinsSent removeObjectForKey:[self foldCase:name]];
		channel.name = name;
		channel.joined = YES;
		[channel.members removeAllObjects];
	}
	FDIRCMember *member = [self memberInChannel:channel nick:nick create:YES];
	member.user = message.sourceUser;
	member.host = message.sourceHost;
	if ([self hasCapability:@"extended-join"] && message.params.count >= 3) {
		NSString *account = [message paramAtIndex:1];
		member.account = [account isEqualToString:@"*"] ? nil : account;
		member.realname = [message paramAtIndex:2];
	} else if (message.tags[@"account"]) {
		member.account = message.tags[@"account"];
	}

	FDIRCEvent *event = [self eventOfType:FDIRCEventJoin];
	event.channel = channel.name;
	event.nick = nick;
	event.info = @{@"user": member.user ?: @"", @"host": member.host ?: @"", @"account": member.account ?: @"", @"realname": member.realname ?: @""};
	event.isSelf = isSelf;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)handlePart:(FDIRCMessage *)message
{
	NSString *name = [message paramAtIndex:0];
	NSString *nick = message.sourceNick;
	FDIRCChannel *channel = name ? [self channelNamed:name] : nil;
	if (!channel || !nick) return;
	BOOL isSelf = [self isOwnNick:nick];
	[channel.members removeObjectForKey:[self foldCase:nick]];
	if (isSelf) {
		channel.joined = NO;
		[_channels removeObjectForKey:[self foldCase:name]];
		[_historyRequested removeObject:[self foldCase:name]];
	}
	FDIRCEvent *event = [self eventOfType:FDIRCEventPart];
	event.channel = channel.name;
	event.nick = nick;
	event.text = message.params.count > 1 ? message.lastParam : nil;
	event.isSelf = isSelf;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)handleKick:(FDIRCMessage *)message
{
	NSString *name = [message paramAtIndex:0];
	NSString *kicked = [message paramAtIndex:1];
	FDIRCChannel *channel = name ? [self channelNamed:name] : nil;
	if (!channel || !kicked) return;
	BOOL isSelf = [self isOwnNick:kicked];
	[channel.members removeObjectForKey:[self foldCase:kicked]];
	if (isSelf) {
		channel.joined = NO;
		[_historyRequested removeObject:[self foldCase:name]];
	}
	FDIRCEvent *event = [self eventOfType:FDIRCEventKick];
	event.channel = channel.name;
	event.nick = message.sourceNick;
	event.otherNick = kicked;
	event.text = message.params.count > 2 ? message.lastParam : nil;
	event.isSelf = isSelf;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)handleQuit:(FDIRCMessage *)message
{
	NSString *nick = message.sourceNick;
	if (!nick) return;
	NSMutableArray *names = [NSMutableArray array];
	for (FDIRCChannel *channel in [self channelsContainingNick:nick]) {
		[channel.members removeObjectForKey:[self foldCase:nick]];
		[names addObject:channel.name];
	}
	FDIRCEvent *event = [self eventOfType:FDIRCEventQuit];
	event.nick = nick;
	event.text = message.lastParam;
	event.channels = names;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)handleNick:(FDIRCMessage *)message
{
	NSString *oldNick = message.sourceNick;
	NSString *newNick = [message paramAtIndex:0];
	if (!oldNick || !newNick) return;
	BOOL isSelf = [self isOwnNick:oldNick];
	NSMutableArray *names = [NSMutableArray array];
	for (FDIRCChannel *channel in [self channelsContainingNick:oldNick]) {
		FDIRCMember *member = channel.members[[self foldCase:oldNick]];
		[channel.members removeObjectForKey:[self foldCase:oldNick]];
		member.nick = newNick;
		channel.members[[self foldCase:newNick]] = member;
		[names addObject:channel.name];
	}
	if (isSelf) self.nickname = newNick;
	FDIRCEvent *event = [self eventOfType:isSelf ? FDIRCEventOwnNick : FDIRCEventNick];
	event.nick = oldNick;
	event.otherNick = newNick;
	event.channels = names;
	event.isSelf = isSelf;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)handleTopic:(FDIRCMessage *)message
{
	NSString *name = [message paramAtIndex:0];
	FDIRCChannel *channel = name ? [self channelNamed:name] : nil;
	if (!channel) return;
	channel.topic = message.params.count > 1 ? message.lastParam : @"";
	channel.topicSetter = message.sourceNick;
	channel.topicDate = message.serverTime ?: [NSDate date];
	FDIRCEvent *event = [self eventOfType:FDIRCEventTopic];
	event.channel = channel.name;
	event.nick = message.sourceNick;
	event.text = channel.topic;
	event.date = channel.topicDate;
	event.isHistory = [self isHistoryMessage:message];
	[self emit:event];
}

- (void)handleMode:(FDIRCMessage *)message
{
	NSString *target = [message paramAtIndex:0];
	if (!target || message.params.count < 2) return;
	if (![self isChannelName:target]) {
		// User modes on ourselves; nothing to track beyond showing them.
		FDIRCEvent *event = [self eventOfType:FDIRCEventInfo];
		event.text = [NSString stringWithFormat:@"Your modes are now %@", [[message.params subarrayWithRange:NSMakeRange(1, message.params.count - 1)] componentsJoinedByString:@" "]];
		[self emit:event];
		return;
	}
	FDIRCChannel *channel = [self channelNamed:target];
	NSString *modes = [message paramAtIndex:1];
	NSArray *arguments = message.params.count > 2 ? [message.params subarrayWithRange:NSMakeRange(2, message.params.count - 2)] : @[];
	NSMutableArray *changedNicks = [NSMutableArray array];
	[self applyModes:modes arguments:arguments toChannel:channel changedNicks:changedNicks];

	FDIRCEvent *event = [self eventOfType:FDIRCEventMode];
	event.channel = channel.name ?: target;
	event.nick = message.sourceNick ?: message.source;
	event.text = [[message.params subarrayWithRange:NSMakeRange(1, message.params.count - 1)] componentsJoinedByString:@" "];
	event.channels = changedNicks;
	event.isHistory = [self isHistoryMessage:message];
	event.date = message.serverTime ?: [NSDate date];
	[self emit:event];
}

- (void)applyModes:(NSString *)modes arguments:(NSArray<NSString *> *)arguments toChannel:(nullable FDIRCChannel *)channel changedNicks:(NSMutableArray *)changedNicks
{
	BOOL adding = YES;
	NSUInteger argumentIndex = 0;
	NSString *listModes = _chanModes.count > 0 ? _chanModes[0] : @"";
	NSString *alwaysParam = _chanModes.count > 1 ? _chanModes[1] : @"";
	NSString *setParam = _chanModes.count > 2 ? _chanModes[2] : @"";
	NSMutableString *flagModes = [(channel.modes ?: @"") mutableCopy];

	for (NSUInteger i = 0; i < modes.length; i++) {
		unichar c = [modes characterAtIndex:i];
		NSString *mode = [NSString stringWithCharacters:&c length:1];
		if (c == '+') { adding = YES; continue; }
		if (c == '-') { adding = NO; continue; }

		if ([_prefixModes rangeOfString:mode].location != NSNotFound) {
			NSString *nick = argumentIndex < arguments.count ? arguments[argumentIndex++] : nil;
			FDIRCMember *member = (nick && channel) ? [self memberInChannel:channel nick:nick create:NO] : nil;
			if (member) {
				NSMutableString *memberModes = [NSMutableString string];
				for (NSUInteger p = 0; p < _prefixModes.length; p++) {
					NSString *candidate = [_prefixModes substringWithRange:NSMakeRange(p, 1)];
					BOOL has = [member.modes rangeOfString:candidate].location != NSNotFound;
					if ([candidate isEqualToString:mode]) has = adding;
					if (has) [memberModes appendString:candidate];
				}
				member.modes = memberModes;
				[changedNicks addObject:member.nick];
			}
		} else if ([listModes rangeOfString:mode].location != NSNotFound || [alwaysParam rangeOfString:mode].location != NSNotFound) {
			NSString *argument = argumentIndex < arguments.count ? arguments[argumentIndex++] : nil;
			if (c == 'k' && channel) channel.key = adding ? argument : nil;
		} else if ([setParam rangeOfString:mode].location != NSNotFound) {
			if (adding) argumentIndex++;
		} else {
			NSRange existing = [flagModes rangeOfString:mode];
			if (adding && existing.location == NSNotFound) [flagModes appendString:mode];
			if (!adding && existing.location != NSNotFound) [flagModes deleteCharactersInRange:existing];
		}
	}
	if (channel) channel.modes = flagModes;
}

- (void)updateMembersForNick:(NSString *)nick block:(void (^)(FDIRCMember *member))block
{
	for (FDIRCChannel *channel in [self channelsContainingNick:nick]) {
		block(channel.members[[self foldCase:nick]]);
	}
}

- (void)emitMemberChange:(NSString *)nick
{
	FDIRCEvent *event = [self eventOfType:FDIRCEventMemberChanged];
	event.nick = nick;
	event.channels = [[self channelsContainingNick:nick] valueForKey:@"name"];
	[self emit:event];
}

- (void)handleAway:(FDIRCMessage *)message
{
	NSString *nick = message.sourceNick;
	if (!nick) return;
	NSString *text = message.params.count ? message.lastParam : nil;
	[self updateMembersForNick:nick block:^(FDIRCMember *member) { member.away = (text != nil); }];
	FDIRCEvent *event = [self eventOfType:FDIRCEventAway];
	event.nick = nick;
	event.text = text;
	event.channels = [[self channelsContainingNick:nick] valueForKey:@"name"];
	[self emit:event];
}

- (void)handleAccount:(FDIRCMessage *)message
{
	NSString *nick = message.sourceNick;
	NSString *account = [message paramAtIndex:0];
	if (!nick) return;
	if ([self isOwnNick:nick]) self.ownAccount = [account isEqualToString:@"*"] ? nil : account;
	[self updateMembersForNick:nick block:^(FDIRCMember *member) { member.account = [account isEqualToString:@"*"] ? nil : account; }];
	[self emitMemberChange:nick];
}

- (void)handleChghost:(FDIRCMessage *)message
{
	NSString *nick = message.sourceNick;
	if (!nick || message.params.count < 2) return;
	[self updateMembersForNick:nick block:^(FDIRCMember *member) {
		member.user = [message paramAtIndex:0];
		member.host = [message paramAtIndex:1];
	}];
	[self emitMemberChange:nick];
}

- (void)handleSetname:(FDIRCMessage *)message
{
	NSString *nick = message.sourceNick;
	if (!nick) return;
	[self updateMembersForNick:nick block:^(FDIRCMember *member) { member.realname = message.lastParam; }];
	[self emitMemberChange:nick];
}

- (void)handleInvite:(FDIRCMessage *)message
{
	NSString *invited = [message paramAtIndex:0];
	NSString *channel = [message paramAtIndex:1];
	if (!channel) return;
	FDIRCEvent *event = [self eventOfType:FDIRCEventInvite];
	event.nick = message.sourceNick;
	event.channel = channel;
	event.otherNick = invited;
	event.isSelf = [self isOwnNick:invited];
	[self emit:event];
}

- (void)handleMarkread:(FDIRCMessage *)message
{
	NSString *target = [message paramAtIndex:0];
	NSString *value = [message paramAtIndex:1];
	if (!target || ![value hasPrefix:@"timestamp="]) return;
	NSDate *date = [FDIRCMessage dateFromServerTime:[value substringFromIndex:10]];
	if (!date) return;
	FDIRCEvent *event = [self eventOfType:FDIRCEventReadMarker];
	event.channel = target;
	event.date = date;
	[self emit:event];
}

- (void)handleBatch:(FDIRCMessage *)message
{
	NSString *reference = [message paramAtIndex:0];
	if (reference.length < 2) return;
	NSString *name = [reference substringFromIndex:1];
	if ([reference hasPrefix:@"+"]) {
		FDIRCBatch *batch = [[FDIRCBatch alloc] init];
		batch.type = [message paramAtIndex:1] ?: @"";
		batch.params = message.params.count > 2 ? [message.params subarrayWithRange:NSMakeRange(2, message.params.count - 2)] : @[];
		batch.parent = message.tags[@"batch"];
		batch.messages = [NSMutableArray array];
		_batches[name] = batch;
	} else if ([reference hasPrefix:@"-"]) {
		FDIRCBatch *batch = _batches[name];
		if ([batch.type isEqualToString:@"draft/multiline"] && batch.messages.count) {
			[self deliverMultiline:batch];
		}
		[_batches removeObjectForKey:name];
		if (!_batches.count) [_historyCutoffs removeAllObjects];
		if ([batch.type isEqualToString:@"chathistory"] || [batch.type isEqualToString:@"draft/chathistory"]) {
			[self continueHistoryAfterBatch:batch];
		}
	}
}

- (void)deliverMultiline:(FDIRCBatch *)batch
{
	FDIRCMessage *first = batch.messages.firstObject;
	NSMutableString *text = [NSMutableString string];
	for (FDIRCMessage *part in batch.messages) {
		if (text.length && !part.tags[@"draft/multiline-concat"]) [text appendString:@"\n"];
		[text appendString:part.lastParam ?: @""];
	}
	FDIRCMessage *combined = [FDIRCMessage messageWithCommand:first.command params:@[[first paramAtIndex:0] ?: @"", text]];
	combined.source = first.source;
	NSMutableDictionary *tags = [first.tags mutableCopy];
	// The batch's own tags (msgid, time) describe the whole message; the batch's parent decides history.
	[tags removeObjectForKey:@"batch"];
	if (batch.parent) tags[@"batch"] = batch.parent;
	combined.tags = tags;
	[self dispatchMessage:combined];
}

- (void)handleChathistoryTarget:(FDIRCMessage *)message
{
	// Inside a draft/chathistory-targets batch: CHATHISTORY TARGETS <target> <timestamp>
	if (![[[message paramAtIndex:0] uppercaseString] isEqualToString:@"TARGETS"]) return;
	NSString *target = [message paramAtIndex:1];
	if (!target || [self isChannelName:target]) return;
	[self requestHistoryForConversation:target];
}

#pragma mark Numerics

- (void)handleNumeric:(FDIRCMessage *)message
{
	NSInteger code = message.command.integerValue;
	NSArray<NSString *> *params = message.params;
	NSString *second = params.count > 1 ? params[1] : nil;
	// An error about a channel answers a JOIN that is still waiting.
	if (code >= 400 && code < 600 && second) [_joinsSent removeObjectForKey:[self foldCase:second]];

	switch (code) {
		case 1: [self didRegister:message]; return;
		case 5: [self handleISupport:message]; return;
		case 2: case 3: case 4: case 250: case 251: case 252: case 253: case 254: case 255: case 265: case 266: case 396:
			return;
		case 375: [_motd removeAllObjects]; return;
		case 372: [_motd addObject:message.lastParam ?: @""]; return;
		case 376: case 422: [self finishMOTD]; return;
		case 421: case 451:
			// A server from before IRCv3 does not know CAP: register at once instead of waiting it out, and
			// send it no CAP END, which it would only refuse again.
			if (!_capLSDone && [second caseInsensitiveCompare:@"CAP"] == NSOrderedSame) {
				_capEnded = YES;
				[self finishCapabilityListing];
				return;
			}
			break;
		case 432: case 433: case 436: case 437:
			if (!self.registered) {
				self.nickname = [self nextNickAfterCollision];
				[self sendImmediately:[FDIRCMessage messageWithCommand:@"NICK" params:@[self.nickname]].line];
				return;
			}
			break;
		case 900: {
			NSString *account = params.count > 2 ? params[2] : nil;
			if (account.length) self.ownAccount = account;
			return;
		}
		case 903: case 907: [self saslSucceeded]; return;
		case 902: case 904: case 905: case 906: case 908:
			if (_saslState == FDSASLInProgress) {
				if (code == 908) return; // the mechanism list; 904 follows
				[self saslFailed:message.lastParam ?: @"SASL authentication failed."];
				return;
			}
			return;
		case 464:
			[self closeWithError:[self errorWithCode:FDIRCSessionErrorAuthenticationFailed description:message.lastParam ?: @"Incorrect password."]];
			return;
		case 465:
			[self closeWithError:[self errorWithCode:FDIRCSessionErrorBanned description:message.lastParam ?: @"You are banned from this server."]];
			return;
		case 332: {
			FDIRCChannel *channel = second ? [self ensureChannel:second] : nil;
			channel.topic = message.lastParam;
			FDIRCEvent *event = [self eventOfType:FDIRCEventTopic];
			event.channel = channel.name;
			event.text = channel.topic;
			event.isInitial = YES;
			[self emit:event];
			return;
		}
		case 333: {
			FDIRCChannel *channel = second ? [self channelNamed:second] : nil;
			if (!channel || params.count < 4) return;
			NSString *setter = params[2];
			NSRange bang = [setter rangeOfString:@"!"];
			channel.topicSetter = bang.location == NSNotFound ? setter : [setter substringToIndex:bang.location];
			channel.topicDate = [NSDate dateWithTimeIntervalSince1970:params[3].doubleValue];
			FDIRCEvent *event = [self eventOfType:FDIRCEventTopic];
			event.channel = channel.name;
			event.nick = channel.topicSetter;
			event.text = channel.topic;
			event.date = channel.topicDate;
			event.isInitial = YES;
			event.flag = YES; // setter information only
			[self emit:event];
			return;
		}
		case 331: {
			FDIRCChannel *channel = second ? [self channelNamed:second] : nil;
			channel.topic = nil;
			return;
		}
		case 353: [self handleNames:message]; return;
		case 366: [self finishNames:second]; return;
		case 324: {
			FDIRCChannel *channel = second ? [self channelNamed:second] : nil;
			if (channel && params.count > 2) {
				channel.modes = @"";
				[self applyModes:params[2] arguments:params.count > 3 ? [params subarrayWithRange:NSMakeRange(3, params.count - 3)] : @[] toChannel:channel changedNicks:[NSMutableArray array]];
			}
			break;
		}
		case 311: case 312: case 313: case 317: case 319: case 330: case 671: case 276: case 338: case 307: case 320: case 378: case 379:
			[self collectWhois:message code:code];
			return;
		case 318: [self finishWhois:second]; return;
		case 321: [_channelList removeAllObjects]; return;
		case 322:
			if (params.count >= 3) [_channelList addObject:@{@"channel": params[1], @"users": @([params[2] integerValue]), @"topic": [FDIRCFormatting strippedString:params.count > 3 ? params[3] : @""]}];
			if (_channelList.count >= 500) [self flushChannelList:NO];
			return;
		case 323: [self flushChannelList:YES]; return;
		// Fadim sends WHO only when the user types /who: 352, 354 (WHOX) and 315 answer them, so
		// they go on to the user like any other reply below.
		case 352: [self handleWho:message]; return;
		case 730: case 731: {
			FDIRCEvent *event = [self eventOfType:FDIRCEventMonitor];
			NSMutableArray *nicks = [NSMutableArray array];
			for (NSString *item in [message.lastParam componentsSeparatedByString:@","]) {
				NSRange bang = [item rangeOfString:@"!"];
				[nicks addObject:bang.location == NSNotFound ? item : [item substringToIndex:bang.location]];
			}
			event.channels = nicks;
			event.flag = (code == 730);
			[self emit:event];
			return;
		}
		case 732: case 733: case 734: return;
		case 305: case 306: {
			self.awayMessage = (code == 306) ? (self.awayMessage ?: @"") : nil;
			return;
		}
		case 301: {
			FDIRCEvent *event = [self eventOfType:FDIRCEventAway];
			event.nick = second;
			event.text = message.lastParam;
			event.isInitial = YES;
			[self emit:event];
			return;
		}
		default:
			break;
	}

	BOOL error = (code >= 400 && code < 600) || code == 723;
	FDIRCEvent *event = [self eventOfType:error ? FDIRCEventError : FDIRCEventInfo];
	event.numeric = message.command;
	NSArray *rest = params.count > 1 ? [params subarrayWithRange:NSMakeRange(1, params.count - 1)] : @[];
	if (rest.count > 1 && ([self isChannelName:rest[0]] || (error && code != 421))) {
		NSString *subject = rest[0];
		if ([self isChannelName:subject]) event.channel = subject;
		else event.nick = subject;
		event.text = [[rest subarrayWithRange:NSMakeRange(1, rest.count - 1)] componentsJoinedByString:@" "];
	} else {
		event.text = [rest componentsJoinedByString:@" "];
	}
	// Join failures: the account needs to know the channel will not open.
	event.flag = (code == 403 || code == 405 || code == 471 || code == 473 || code == 474 || code == 475 || code == 476 || code == 477 || code == 489);
	[self emit:event];
}

- (void)finishMOTD
{
	if (_motdRequested) {
		_motdRequested = NO;
		FDIRCEvent *event = [self eventOfType:FDIRCEventInfo];
		event.text = [_motd componentsJoinedByString:@"\n"];
		event.numeric = @"375";
		[self emit:event];
	}
	[self becomeReady];
}

- (void)handleISupport:(FDIRCMessage *)message
{
	NSArray *tokens = message.params.count > 2 ? [message.params subarrayWithRange:NSMakeRange(1, message.params.count - 2)] : @[];
	for (NSString *token in tokens) {
		if ([token hasPrefix:@"-"]) {
			[_isupport removeObjectForKey:[token substringFromIndex:1].uppercaseString];
			continue;
		}
		NSRange equals = [token rangeOfString:@"="];
		NSString *key = (equals.location == NSNotFound ? token : [token substringToIndex:equals.location]).uppercaseString;
		NSString *value = equals.location == NSNotFound ? @"" : [token substringFromIndex:equals.location + 1];
		_isupport[key] = value;
		if ([key isEqualToString:@"PREFIX"]) {
			NSRange close = [value rangeOfString:@")"];
			if ([value hasPrefix:@"("] && close.location != NSNotFound) {
				_prefixModes = [value substringWithRange:NSMakeRange(1, close.location - 1)];
				_prefixChars = [value substringFromIndex:close.location + 1];
			}
		} else if ([key isEqualToString:@"CHANTYPES"]) {
			_chanTypes = value;
		} else if ([key isEqualToString:@"CHANMODES"]) {
			_chanModes = [value componentsSeparatedByString:@","];
		} else if ([key isEqualToString:@"CASEMAPPING"]) {
			_caseMapping = value.lowercaseString;
		}
	}
}

- (void)handleNames:(FDIRCMessage *)message
{
	NSString *name = message.params.count >= 3 ? message.params[message.params.count - 2] : nil;
	if (!name) return;
	NSString *key = [self foldCase:name];
	NSMutableArray *pending = _pendingNames[key];
	if (!pending) {
		pending = [NSMutableArray array];
		_pendingNames[key] = pending;
	}
	for (NSString *entry in [message.lastParam componentsSeparatedByString:@" "]) {
		if (entry.length == 0) continue;
		NSUInteger index = 0;
		NSMutableString *modes = [NSMutableString string];
		while (index < entry.length) {
			NSString *character = [entry substringWithRange:NSMakeRange(index, 1)];
			NSRange position = [_prefixChars rangeOfString:character];
			if (position.location == NSNotFound) break;
			if (position.location < _prefixModes.length) [modes appendString:[_prefixModes substringWithRange:NSMakeRange(position.location, 1)]];
			index++;
		}
		NSString *mask = [entry substringFromIndex:index];
		FDIRCMessage *parsed = [FDIRCMessage messageWithLine:[NSString stringWithFormat:@":%@ X", mask]];
		FDIRCMember *member = [[FDIRCMember alloc] init];
		member.nick = parsed.sourceNick ?: mask;
		member.user = parsed.sourceUser;
		member.host = parsed.sourceHost;
		// Order the modes by rank, highest first.
		NSMutableString *ordered = [NSMutableString string];
		for (NSUInteger p = 0; p < _prefixModes.length; p++) {
			NSString *candidate = [_prefixModes substringWithRange:NSMakeRange(p, 1)];
			if ([modes rangeOfString:candidate].location != NSNotFound) [ordered appendString:candidate];
		}
		member.modes = ordered;
		[pending addObject:member];
	}
}

- (void)finishNames:(nullable NSString *)name
{
	if (!name) return;
	NSString *key = [self foldCase:name];
	NSArray<FDIRCMember *> *pending = _pendingNames[key];
	[_pendingNames removeObjectForKey:key];
	FDIRCChannel *channel = [self channelNamed:name];
	if (!channel) return;
	NSMutableDictionary *members = [NSMutableDictionary dictionary];
	for (FDIRCMember *member in pending) {
		FDIRCMember *existing = channel.members[[self foldCase:member.nick]];
		if (existing) {
			if (!member.user) member.user = existing.user;
			if (!member.host) member.host = existing.host;
			member.account = existing.account;
			member.realname = existing.realname;
			member.away = existing.away;
		}
		members[[self foldCase:member.nick]] = member;
	}
	[channel.members setDictionary:members];

	FDIRCEvent *event = [self eventOfType:FDIRCEventNames];
	event.channel = channel.name;
	[self emit:event];

	if (channel.joined) [self requestHistoryForConversation:channel.name];
}

- (void)handleWho:(FDIRCMessage *)message
{
	// 352 me #channel user host server nick flags :hops realname
	if (message.params.count < 8) return;
	FDIRCChannel *channel = [self channelNamed:message.params[1]];
	NSString *nick = message.params[5];
	FDIRCMember *member = channel ? [self memberInChannel:channel nick:nick create:NO] : nil;
	NSString *last = message.lastParam;
	NSRange space = [last rangeOfString:@" "];
	NSString *realname = space.location != NSNotFound ? [last substringFromIndex:space.location + 1] : @"";
	BOOL away = [message.params[6] hasPrefix:@"G"];
	if (member) {
		member.user = message.params[2];
		member.host = message.params[3];
		member.away = away;
		member.realname = realname;
	}

	FDIRCEvent *event = [self eventOfType:FDIRCEventInfo];
	event.numeric = message.command;
	if ([self isChannelName:message.params[1]]) event.channel = message.params[1];
	event.nick = nick;
	event.text = [NSString stringWithFormat:@"%@ (%@@%@)%@%@%@", nick, message.params[2], message.params[3],
	              realname.length ? @" " : @"", [FDIRCFormatting strippedString:realname], away ? @", away" : @""];
	[self emit:event];
}

- (void)collectWhois:(FDIRCMessage *)message code:(NSInteger)code
{
	NSString *nick = [message paramAtIndex:1];
	if (!nick) return;
	NSString *key = [self foldCase:nick];
	NSMutableDictionary *info = _whois[key];
	if (!info) {
		info = [NSMutableDictionary dictionaryWithObject:nick forKey:@"nick"];
		_whois[key] = info;
	}
	NSArray *params = message.params;
	switch (code) {
		case 311:
			if (params.count >= 6) {
				info[@"user"] = params[2];
				info[@"host"] = params[3];
				info[@"realname"] = params[5];
			}
			break;
		case 312:
			if (params.count >= 4) {
				info[@"server"] = params[2];
				info[@"serverInfo"] = params[3];
			}
			break;
		case 313: info[@"operator"] = message.lastParam ?: @""; break;
		case 317:
			if (params.count >= 4) {
				info[@"idle"] = @([params[2] doubleValue]);
				info[@"signon"] = [NSDate dateWithTimeIntervalSince1970:[params[3] doubleValue]];
			}
			break;
		case 319: {
			NSString *existing = info[@"channels"];
			info[@"channels"] = existing ? [existing stringByAppendingFormat:@" %@", message.lastParam] : message.lastParam;
			break;
		}
		case 330: if (params.count >= 3) info[@"account"] = params[2]; break;
		case 307: info[@"registered"] = @YES; break;
		case 671: info[@"secure"] = @YES; break;
		case 276: info[@"certfp"] = message.lastParam ?: @""; break;
		case 338: if (params.count >= 3) info[@"actualHost"] = params[2]; break;
		case 378: info[@"connectingFrom"] = message.lastParam ?: @""; break;
		default: {
			NSMutableArray *other = [info[@"other"] mutableCopy] ?: [NSMutableArray array];
			[other addObject:message.lastParam ?: @""];
			info[@"other"] = other;
			break;
		}
	}
}

- (void)finishWhois:(nullable NSString *)nick
{
	if (!nick) return;
	NSString *key = [self foldCase:nick];
	NSDictionary *info = _whois[key];
	[_whois removeObjectForKey:key];
	FDIRCEvent *event = [self eventOfType:FDIRCEventWhois];
	event.nick = nick;
	event.info = info ?: @{@"nick": nick};
	[self emit:event];
}

- (void)flushChannelList:(BOOL)complete
{
	FDIRCEvent *event = [self eventOfType:FDIRCEventChannelList];
	event.entries = [_channelList copy];
	event.flag = complete;
	[_channelList removeAllObjects];
	[self emit:event];
}

@end
