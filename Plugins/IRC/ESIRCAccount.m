/*
 * Adium is the legal property of its developers, whose names are listed in the copyright file included
 * with this source distribution.
 *
 * This program is free software; you can redistribute it and/or modify it under the terms of the GNU
 * General Public License as published by the Free Software Foundation; either version 2 of the License,
 * or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
 * the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
 * Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along with this program; if not,
 * write to the Free Software Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA  02111-1307, USA.
 */

#import "ESIRCAccount.h"
#import "FDIRCSession.h"
#import "FDIRCFormatting.h"
#import "FDIRCServices.h"
#import "FDIRCSTS.h"
#import "FDIRCCertificateTrust.h"
#import "FDIRCClientCertificate.h"
#import "FDIRCChannelListWindowController.h"
#import <Adium/AIChat.h>
#import <Adium/AIContentMessage.h>
#import <Adium/AIContentEvent.h>
#import <Adium/AIContentTyping.h>
#import <Adium/AIListContact.h>
#import <Adium/AIListGroup.h>
#import <Adium/AIService.h>
#import <Adium/AIStatus.h>
#import <Adium/AIChatControllerProtocol.h>
#import <Adium/AIContactControllerProtocol.h>
#import <Adium/AIContentControllerProtocol.h>
#import <Adium/AIInterfaceControllerProtocol.h>
#import <Adium/AIMenuControllerProtocol.h>
#import <Adium/AIPreferenceControllerProtocol.h>
#import <Adium/AIStatusControllerProtocol.h>
#import <Adium/AIContactObserverManager.h>
#import "AIMessageViewController.h"
#import <AIUtilities/AIMenuAdditions.h>
#import <AIUtilities/AIAttributedStringAdditions.h>
#import <AIUtilities/AIStringAdditions.h>
#import <AIUtilities/AIFontAdditions.h>

/// How long a command's replies go to the chat it was typed in.
static const NSTimeInterval FDReplyChatLifetime = 60.0;
/// Seconds after which a remote "typing" state is dropped if nothing follows it.
static const NSTimeInterval FDTypingTimeout = 6.0;
/// Seconds between writes of the last-seen times to the preferences.
static const NSTimeInterval FDLastSeenSaveDelay = 30.0;
static const NSUInteger FDLastSeenIDLimit = 1000;

@interface ESIRCAccount () <FDIRCSessionDelegate>
@end

@implementation ESIRCAccount {
	FDIRCSession *_session;
	NSInteger _lastErrorCode;
	NSString *_lastErrorDomain;
	NSMutableDictionary<NSString *, NSDate *> *_lastSeen;
	NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_lastSeenIDs;
	BOOL _lastSeenSaveScheduled;
	NSMutableSet<NSString *> *_closingChannels;
	NSString *_nextQuitMessage;
	// A server that requires TLS (sts) moved this account from plaintext to this port, until it says how long.
	NSString *_secureUpgradeHost;
	uint16_t _secureUpgradePort;
	// The connection being made must be secure, so a certificate the system does not trust is refused.
	BOOL _connectingUnderSTS;
	AIChat *_replyChat;
	NSDate *_replyChatDate;
	NSMutableDictionary<NSString *, NSDate *> *_readMarkers;
	// Chats whose members changed in the lines being handled; their member lists update once, after them.
	NSMutableArray<AIChat *> *_chatsChangingMembers;
}

#pragma mark Lifecycle

- (void)initAccount
{
	[super initAccount];

	[adium.preferenceController registerDefaults:@{KEY_CONNECT_PORT: @6697,
	                                               KEY_IRC_USE_SSL: @YES,
	                                               KEY_IRC_ENCODING: @"UTF-8",
	                                               KEY_IRC_AUTHENTICATION: @(FDIRCAuthenticationAutomatic)}
	                                    forGroup:GROUP_ACCOUNT_STATUS
	                                      object:self];

	_lastSeen = [NSMutableDictionary dictionary];
	NSDictionary *stored = [self preferenceForKey:KEY_IRC_LAST_SEEN group:GROUP_ACCOUNT_STATUS];
	if ([stored isKindOfClass:[NSDictionary class]]) {
		[stored enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
			if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSDate class]]) self->_lastSeen[key] = value;
		}];
	}
	_lastSeenIDs = [NSMutableDictionary dictionary];
	NSDictionary *storedIDs = [self preferenceForKey:KEY_IRC_LAST_SEEN_IDS group:GROUP_ACCOUNT_STATUS];
	if ([storedIDs isKindOfClass:[NSDictionary class]]) {
		[storedIDs enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
			if (![key isKindOfClass:[NSString class]] || ![value isKindOfClass:[NSArray class]] || !self->_lastSeen[key]) return;
			NSMutableSet *ids = [NSMutableSet set];
			for (id msgid in value) if ([msgid isKindOfClass:[NSString class]]) [ids addObject:msgid];
			self->_lastSeenIDs[key] = ids;
		}];
	}
	_closingChannels = [NSMutableSet set];
	_readMarkers = [NSMutableDictionary dictionary];

	[[NSNotificationCenter defaultCenter] addObserver:self
	                                         selector:@selector(chatBecameActive:)
	                                             name:Chat_BecameActive
	                                           object:nil];
}

- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	[NSObject cancelPreviousPerformRequestsWithTarget:self];
}

/*!
 * @brief Our explicit formatted UID contains our hostname, so we can differentiate ourself.
 */
- (NSString *)explicitFormattedUID
{
	if (self.host.length) {
		return [NSString stringWithFormat:@"%@ (%@)", self.host, self.displayName];
	} else {
		return self.displayName;
	}
}

- (NSString *)currentNick
{
	return _session.registered ? _session.nickname : (self.formattedUID ?: self.UID);
}

- (NSString *)displayName
{
	return self.currentNick;
}

- (NSString *)defaultUsername
{
	return @"fadim";
}

- (NSString *)defaultRealname
{
	return AILocalizedString(@"Fadim User", nil);
}

#pragma mark IRC-ism overloads

- (BOOL)chatShouldAutocompleteUID:(AIChat *)inChat
{
	return YES;
}

/*!
 * @brief Use the object ID for password name
 *
 * Several accounts can share a nick on different servers; the internal ID keeps their passwords apart.
 */
- (BOOL)useInternalObjectIDForPasswordName
{
	return YES;
}

- (BOOL)shouldDisplayOutgoingMUCMessages
{
	return NO;
}

- (BOOL)groupChatsSupportTopic
{
	return YES;
}

- (BOOL)joiningGroupChatRequiresCreationDictionary
{
	return YES;
}

- (BOOL)shouldSendAutoreplyToMessage:(AIContentMessage *)message
{
	return NO;
}

- (BOOL)supportsAutoReplies
{
	return NO;
}

/*!
 * @brief Server contacts can receive messages while offline: sending one is a reason to connect.
 */
static BOOL FDContactIsServiceContact(NSString *contactUID)
{
	return (([contactUID caseInsensitiveCompare:@"nickserv"] == NSOrderedSame) ||
			([contactUID caseInsensitiveCompare:@"chanserv"] == NSOrderedSame) ||
			([contactUID rangeOfString:@"-connect" options:(NSBackwardsSearch | NSCaseInsensitiveSearch | NSAnchoredSearch)].location != NSNotFound));
}

- (BOOL)canSendOfflineMessageToContact:(AIListContact *)inContact
{
	return FDContactIsServiceContact(inContact.UID);
}

/*!
 * @brief Don't log service contacts.
 */
- (BOOL)shouldLogChat:(AIChat *)chat
{
	NSString *source = chat.listObject.UID;
	return !(source && FDContactIsServiceContact(source)) && [super shouldLogChat:chat];
}

- (void)openInspectorForContactInfo:(AIListContact *)theContact
{
	[[NSNotificationCenter defaultCenter] postNotificationName:@"AIShowContactInfo" object:theContact];
}

#pragma mark Names

- (NSString *)foldedName:(NSString *)name
{
	return _session ? [_session foldCase:name] : name.lowercaseString;
}

- (AIListContact *)contactForNick:(NSString *)nick
{
	if (!nick.length) return nil;
	AIListContact *contact = [self contactWithUID:[self foldedName:nick]];
	if (![contact.formattedUID isEqualToString:nick]) {
		[contact setFormattedUID:nick notify:NotifyLater];
	}
	return contact;
}

- (AIListContact *)existingContactForNick:(NSString *)nick
{
	if (!nick.length) return nil;
	return [adium.contactController existingContactWithService:self.service account:self UID:[[self foldedName:nick] compactedString]];
}

- (BOOL)isOwnNick:(NSString *)nick
{
	return _session ? [_session name:nick isEqualToName:_session.nickname] : NO;
}

/// The channel or nick a chat talks to.
- (NSString *)targetForChat:(AIChat *)chat
{
	if (chat.isGroupChat) {
		return chat.chatCreationDictionary[@"channel"] ?: chat.displayName ?: chat.name;
	}
	AIListContact *contact = chat.listObject;
	return contact.formattedUID ?: contact.UID;
}

- (AIChat *)existingChatForChannel:(NSString *)channel
{
	return [adium.chatController existingChatWithName:[self.service normalizeChatName:channel] onAccount:self];
}

- (AIChat *)chatForChannel:(NSString *)channel
{
	return [adium.chatController chatWithName:channel
	                               identifier:nil
	                                onAccount:self
	                         chatCreationInfo:@{@"channel": channel}];
}

#pragma mark Connecting

- (NSStringEncoding)configuredEncoding
{
	NSString *name = [self preferenceForKey:KEY_IRC_ENCODING group:GROUP_ACCOUNT_STATUS] ?: @"UTF-8";
	CFStringEncoding encoding = CFStringConvertIANACharSetNameToEncoding((__bridge CFStringRef)name);
	if (encoding == kCFStringEncodingInvalidId) return NSUTF8StringEncoding;
	return CFStringConvertEncodingToNSStringEncoding(encoding);
}

- (FDIRCSessionConfiguration *)sessionConfiguration
{
	FDIRCSessionConfiguration *configuration = [[FDIRCSessionConfiguration alloc] init];
	BOOL useTLS = [[self preferenceForKey:KEY_IRC_USE_SSL group:GROUP_ACCOUNT_STATUS] boolValue];
	configuration.host = self.host;
	configuration.port = (uint16_t)(self.port > 0 ? self.port : (useTLS ? 6697 : 6667));
	configuration.useTLS = useTLS;
	uint16_t securePort = [self requiredSecurePort];
	_connectingUnderSTS = securePort > 0;
	if (securePort && !useTLS) {
		configuration.useTLS = YES;
		configuration.port = securePort;
	}
	configuration.pinnedFingerprints = [NSSet setWithArray:[self preferenceForKey:KEY_IRC_TRUSTED_CERTIFICATES group:GROUP_ACCOUNT_STATUS] ?: @[]];
	configuration.nickname = self.formattedUID ?: self.UID;
	configuration.username = [self preferenceForKey:KEY_IRC_USERNAME group:GROUP_ACCOUNT_STATUS] ?: self.defaultUsername;
	configuration.realname = [self preferenceForKey:KEY_IRC_REALNAME group:GROUP_ACCOUNT_STATUS] ?: self.defaultRealname;
	configuration.password = self.passwordWhileConnected;
	configuration.authenticationMode = (FDIRCAuthenticationMode)[[self preferenceForKey:KEY_IRC_AUTHENTICATION group:GROUP_ACCOUNT_STATUS] integerValue];
	configuration.saslUsername = [self preferenceForKey:KEY_IRC_SASL_USERNAME group:GROUP_ACCOUNT_STATUS];
	configuration.clientIdentity = self.clientCertificate.identity;
	configuration.encoding = [self configuredEncoding];

	FDIRCCTCPReplies replies = FDIRCCTCPReplyPing | FDIRCCTCPReplyClientInfo;
	if ([[self preferenceForKey:KEY_IRC_CTCP_VERSION group:GROUP_ACCOUNT_STATUS] boolValue]) replies |= FDIRCCTCPReplyVersion;
	if ([[self preferenceForKey:KEY_IRC_CTCP_TIME group:GROUP_ACCOUNT_STATUS] boolValue]) replies |= FDIRCCTCPReplyTime;
	configuration.ctcpReplies = replies;
	NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
	configuration.versionReply = [NSString stringWithFormat:@"Fadim %@ (macOS)", version];
	return configuration;
}

/// The TLS port this account's server requires, from its sts policy or a plaintext connection's
/// advertisement; 0 when it requires none.
- (uint16_t)requiredSecurePort
{
	NSString *host = self.host ?: @"";
	if (_secureUpgradePort && [_secureUpgradeHost caseInsensitiveCompare:host] == NSOrderedSame) return _secureUpgradePort;
	return [[FDIRCSTSPolicyStore sharedStore] securePortForHost:host];
}

/// The certificate chosen for this account, if it is still in a keychain.
- (nullable FDIRCClientCertificate *)clientCertificate
{
	NSString *fingerprint = [self preferenceForKey:KEY_IRC_CLIENT_CERTIFICATE group:GROUP_ACCOUNT_STATUS];
	return fingerprint.length ? [FDIRCClientCertificate certificateWithFingerprint:fingerprint] : nil;
}

- (BOOL)usesSASLExternal
{
	return [[self preferenceForKey:KEY_IRC_AUTHENTICATION group:GROUP_ACCOUNT_STATUS] integerValue] == FDIRCAuthenticationSASLExternal;
}

- (void)connect
{
	// Start each attempt without the previous error, so a stale one cannot trigger a reconnect loop.
	[self setLastDisconnectionError:nil];
	_lastErrorCode = 0;
	_lastErrorDomain = nil;
	[super connect];

	if (!self.host.length) {
		[self setLastDisconnectionError:AILocalizedString(@"No server is set for this account.", nil)];
		_lastErrorDomain = FDIRCSessionErrorDomain;
		_lastErrorCode = FDIRCSessionErrorServerError;
		[self didDisconnect];
		return;
	}
	// A chosen certificate that is gone is an error, not a reason to sign in without it.
	NSString *fingerprint = [self preferenceForKey:KEY_IRC_CLIENT_CERTIFICATE group:GROUP_ACCOUNT_STATUS];
	if ((fingerprint.length && !self.clientCertificate) || (self.usesSASLExternal && !fingerprint.length)) {
		[self setLastDisconnectionError:fingerprint.length
		                                ? AILocalizedString(@"The client certificate chosen for this account is no longer in your keychain.", nil)
		                                : AILocalizedString(@"SASL EXTERNAL needs a client certificate. Choose one in the account's options.", nil)];
		_lastErrorDomain = FDIRCSessionErrorDomain;
		_lastErrorCode = FDIRCSessionErrorSASLUnavailable;
		[self didDisconnect];
		return;
	}

	[_session setDelegate:nil];
	[_session disconnectWithMessage:nil];
	_session = [[FDIRCSession alloc] initWithConfiguration:[self sessionConfiguration]];
	_session.delegate = self;
	[_session connect];
}

- (void)disconnect
{
	if (self.online || [self boolValueForProperty:@"isConnecting"]) {
		[super disconnect];
		[self setValue:@YES forProperty:@"isDisconnecting" notify:NotifyNow];
		[self saveLastSeen];

		if (_session) {
			NSString *quit = _nextQuitMessage ?: [self preferenceForKey:KEY_IRC_QUIT_MESSAGE group:GROUP_ACCOUNT_STATUS];
			_nextQuitMessage = nil;
			[_session disconnectWithMessage:quit.length ? quit : @"Fadim"];
		} else {
			[self didDisconnect];
		}
	}
}

- (AIReconnectDelayType)shouldAttemptReconnectAfterDisconnectionError:(NSString **)disconnectionError
{
	if ([_lastErrorDomain isEqualToString:FDIRCSessionErrorDomain]) {
		switch (_lastErrorCode) {
			case FDIRCSessionErrorAuthenticationFailed:
				// A refused certificate stays refused; a password can be typed again, which the next connect asks for.
				return self.usesSASLExternal ? AIReconnectNever : AIReconnectImmediately;
			case FDIRCSessionErrorSASLUnavailable:
			case FDIRCSessionErrorBanned:
				return AIReconnectNever;
			case FDIRCSessionErrorSecureConnectionRequired:
				return AIReconnectImmediately;
			default:
				break;
		}
	} else if ([_lastErrorDomain isEqualToString:FDIRCConnectionErrorDomain] && _lastErrorCode == FDIRCConnectionErrorUntrustedCertificate) {
		// Without sts the trust prompt is already up, and reconnects if the user trusts the certificate.
		return _connectingUnderSTS ? AIReconnectNever : AIReconnectNeverNoMessage;
	}
	return AIReconnectNormally;
}

#pragma mark Session delegate: connection

- (void)sessionDidRegister:(FDIRCSession *)session
{
	if (session != _session) return;
	[self runConnectCommands];
	// didConnect also sends the current status, away or not.
	[self didConnect];
	[self monitorListedContacts];
}

- (void)sessionIsReady:(FDIRCSession *)session
{
}

- (void)session:(FDIRCSession *)session requiresSecureConnectionsFor:(NSTimeInterval)duration
{
	if (session != _session) return;
	[[FDIRCSTSPolicyStore sharedStore] setPolicyForHost:session.configuration.host port:session.configuration.port duration:duration];
	if (duration <= 0) {
		_secureUpgradeHost = nil;
		_secureUpgradePort = 0;
	}
}

- (void)session:(FDIRCSession *)session didDisconnectWithError:(NSError *)error
{
	[self finishMemberChanges];
	if (session != _session) return;
	FDIRCTrustFailure *trustFailure = session.connection.trustFailure;
	// A server that requires TLS counts its policy from when the last connection to it closed.
	NSNumber *secureDuration = session.secureConnectionDuration;
	if (secureDuration.doubleValue > 0) {
		[[FDIRCSTSPolicyStore sharedStore] setPolicyForHost:session.configuration.host port:session.configuration.port duration:secureDuration.doubleValue];
	}
	_session.delegate = nil;
	_session = nil;
	[self saveLastSeen];

	if (error) {
		_lastErrorDomain = error.domain;
		_lastErrorCode = error.code;
		BOOL refused = [error.domain isEqualToString:FDIRCSessionErrorDomain] && error.code == FDIRCSessionErrorAuthenticationFailed;
		if (refused && !self.usesSASLExternal) [self serverReportedInvalidPassword];
		[self setLastDisconnectionError:(refused && self.usesSASLExternal)
		                                ? AILocalizedString(@"The server did not accept the client certificate. Add its fingerprint to your account on the network (for example with NickServ CERT ADD).", nil)
		                                : error.localizedDescription];

		if ([error.domain isEqualToString:FDIRCSessionErrorDomain] && error.code == FDIRCSessionErrorSecureConnectionRequired) {
			_secureUpgradeHost = session.configuration.host;
			_secureUpgradePort = [error.userInfo[FDIRCSessionSecurePortKey] unsignedShortValue];
		}
		if (trustFailure && [error.domain isEqualToString:FDIRCConnectionErrorDomain] && error.code == FDIRCConnectionErrorUntrustedCertificate) {
			if (_connectingUnderSTS) {
				// The server requires a secure connection: no way around a certificate that is not trusted.
				[self setLastDisconnectionError:[NSString stringWithFormat:AILocalizedString(@"%@ requires a secure connection, and its certificate is not trusted: %@", nil),
				                                 session.configuration.host, trustFailure.reason]];
			} else {
				[self askToTrust:trustFailure];
			}
		}
	}
	AILogWithSignature(@"%@ disconnected: %@", self, error);
	[self didDisconnect];
}

- (void)askToTrust:(FDIRCTrustFailure *)failure
{
	__weak ESIRCAccount *weakSelf = self;
	[FDIRCCertificateTrust askToTrust:failure accountName:self.explicitFormattedUID completion:^(BOOL trust) {
		ESIRCAccount *account = weakSelf;
		if (!account || !trust) return;
		NSMutableArray *trusted = [[account preferenceForKey:KEY_IRC_TRUSTED_CERTIFICATES group:GROUP_ACCOUNT_STATUS] mutableCopy] ?: [NSMutableArray array];
		if (![trusted containsObject:failure.fingerprint]) [trusted addObject:failure.fingerprint];
		[account setPreference:trusted forKey:KEY_IRC_TRUSTED_CERTIFICATES group:GROUP_ACCOUNT_STATUS];
		if (!account.online) [account setShouldBeOnline:YES];
		if (!account.online && ![account boolValueForProperty:@"isConnecting"]) [account connect];
	}];
}

- (void)session:(FDIRCSession *)session logLine:(NSString *)line outgoing:(BOOL)outgoing
{
	AILog(@"IRC %@ %@ %@", self.host, outgoing ? @">>" : @"<<", line);
}

- (void)runConnectCommands
{
	NSString *commands = [self preferenceForKey:KEY_IRC_COMMANDS group:GROUP_ACCOUNT_STATUS];
	for (NSString *line in [commands componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
		NSString *command = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if ([command hasPrefix:@"/"]) command = [command substringFromIndex:1];
		command = [command stringByReplacingOccurrencesOfString:@"$me" withString:_session.nickname];
		if (command.length) [self performCommandLine:command inChat:nil];
	}
}

#pragma mark Status

- (void)setStatusState:(AIStatus *)statusState usingStatusMessage:(NSAttributedString *)statusMessage
{
	[self sendAwayForStatus:statusState message:statusMessage.string];
}

- (void)sendAwayForStatus:(AIStatus *)statusState message:(NSString *)message
{
	if (!_session.registered || !statusState) return;
	if (statusState.statusType == AIAvailableStatusType) {
		[_session setAway:nil];
	} else if (statusState.statusType != AIOfflineStatusType) {
		NSString *text = message.length ? message : [adium.statusController descriptionForStateOfStatus:statusState];
		[_session setAway:text.length ? text : AILocalizedString(@"Away", nil)];
	}
}

#pragma mark Last seen and read markers

- (NSDate *)session:(FDIRCSession *)session lastSeenDateForConversation:(NSString *)conversation
{
	return _lastSeen[[self foldedName:conversation]];
}

- (NSSet<NSString *> *)session:(FDIRCSession *)session lastSeenMessageIDsForConversation:(NSString *)conversation
{
	return [_lastSeenIDs[[self foldedName:conversation]] copy];
}

/// Remembers the newest time shown in a conversation, and the msgids shown at exactly that time. A message
/// without a msgid at that time leaves the set as it is: the session skips such messages anyway.
- (void)noteSeen:(NSString *)conversation date:(NSDate *)date msgid:(nullable NSString *)msgid
{
	if (!date) return;
	for (NSString *key in @[[self foldedName:conversation], @"*"]) {
		NSDate *existing = _lastSeen[key];
		NSComparisonResult order = existing ? [date compare:existing] : NSOrderedDescending;
		if (order == NSOrderedDescending) {
			_lastSeen[key] = date;
			_lastSeenIDs[key] = msgid.length ? [NSMutableSet setWithObject:msgid] : nil;
		} else if (order == NSOrderedSame && msgid.length && _lastSeenIDs[key]) {
			[_lastSeenIDs[key] addObject:msgid];
			// Past this many in one millisecond, forget them and fall back to skipping that whole millisecond.
			if (_lastSeenIDs[key].count > FDLastSeenIDLimit) [_lastSeenIDs removeObjectForKey:key];
		}
	}
	if (!_lastSeenSaveScheduled) {
		_lastSeenSaveScheduled = YES;
		[self performSelector:@selector(saveLastSeen) withObject:nil afterDelay:FDLastSeenSaveDelay];
	}
}

- (void)saveLastSeen
{
	_lastSeenSaveScheduled = NO;
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(saveLastSeen) object:nil];
	[self setPreference:[_lastSeen copy] forKey:KEY_IRC_LAST_SEEN group:GROUP_ACCOUNT_STATUS];
	NSMutableDictionary *ids = [NSMutableDictionary dictionary];
	[_lastSeenIDs enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSSet *value, BOOL *stop) { ids[key] = value.allObjects; }];
	[self setPreference:ids forKey:KEY_IRC_LAST_SEEN_IDS group:GROUP_ACCOUNT_STATUS];
}

- (void)chatBecameActive:(NSNotification *)notification
{
	AIChat *chat = notification.object;
	if (chat.account != self || !_session.registered) return;
	NSString *target = [self targetForChat:chat];
	NSDate *seen = _lastSeen[[self foldedName:target]];
	NSDate *marked = _readMarkers[[self foldedName:target]];
	if (seen && (!marked || [seen compare:marked] == NSOrderedDescending)) {
		_readMarkers[[self foldedName:target]] = seen;
		[_session markRead:target date:seen];
	}
}

#pragma mark Chats

- (BOOL)openChat:(AIChat *)chat
{
	chat.hideUserIconAndStatus = YES;
	if (chat.isGroupChat) {
		NSString *channel = [self targetForChat:chat];
		if (_session.registered && ![_session channelNamed:channel].joined) {
			[_session joinChannel:channel key:chat.chatCreationDictionary[@"password"]];
		}
	}
	return YES;
}

- (BOOL)rejoinChat:(AIChat *)chat
{
	if (!chat.isGroupChat) return NO;
	[chat setValue:@YES forProperty:@"Rejoining Chat" notify:NotifyNever];
	NSString *channel = [self targetForChat:chat];
	if (![_session channelNamed:channel].joined) {
		[_session joinChannel:channel key:chat.chatCreationDictionary[@"password"]];
	}
	return YES;
}

- (BOOL)closeChat:(AIChat *)chat
{
	// Leave channels open while quitting, so they come back on the next launch.
	if (adium.isQuitting) return NO;

	if (chat.isGroupChat) {
		NSString *channel = [self targetForChat:chat];
		if ([_session channelNamed:channel].joined) {
			[_closingChannels addObject:[self foldedName:channel]];
			[_session partChannel:channel reason:nil];
		}
	} else {
		[chat setValue:nil forProperty:KEY_TYPING notify:NotifyNow];
	}
	return YES;
}

- (void)setTopic:(NSString *)topic forChat:(AIChat *)chat
{
	if (chat.isGroupChat) [_session setTopic:topic ?: @"" forChannel:[self targetForChat:chat]];
}

- (BOOL)inviteContact:(AIListObject *)contact toChat:(AIChat *)chat withMessage:(NSString *)inviteMessage
{
	if (!chat.isGroupChat || !_session.registered) return NO;
	NSString *nick = [(AIListContact *)contact formattedUID] ?: contact.UID;
	[_session sendCommand:@"INVITE" params:@[nick, [self targetForChat:chat]]];
	return YES;
}

/*!
 * @brief Our flags in a chat
 */
- (AIGroupChatFlags)flagsInChat:(AIChat *)chat
{
	FDIRCMember *member = [_session channelNamed:[self targetForChat:chat]].members[[self foldedName:_session.nickname]];
	return [self flagsForModes:member.modes away:NO];
}

- (AIGroupChatFlags)flagsForModes:(NSString *)modes away:(BOOL)away
{
	AIGroupChatFlags flags = AIGroupChatNone;
	if ([modes rangeOfString:@"v"].location != NSNotFound) flags |= AIGroupChatVoice;
	if ([modes rangeOfString:@"h"].location != NSNotFound) flags |= AIGroupChatHalfOp;
	if ([modes rangeOfString:@"o"].location != NSNotFound || [modes rangeOfString:@"a"].location != NSNotFound) flags |= AIGroupChatOp;
	if ([modes rangeOfString:@"q"].location != NSNotFound) flags |= (AIGroupChatFounder | AIGroupChatOp);
	if (away) flags |= AIGroupChatAway;
	return flags;
}

#pragma mark Sending

- (NSString *)encodedAttributedStringForSendingContentMessage:(AIContentMessage *)inContentMessage
{
	NSString *text = inContentMessage.message.string;
	NSAttributedString *message = inContentMessage.message;

	if ([text hasPrefix:@"/"] && ![text hasPrefix:@"//"] &&
	    [text rangeOfString:@"/me " options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location == NSNotFound) {
		if ([text rangeOfString:@"/say " options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location != NSNotFound) {
			message = [message attributedSubstringFromRange:NSMakeRange(5, message.length - 5)];
		} else {
			// A command: run it, and neither send nor show the line.
			[self performCommandLine:[text substringFromIndex:1] inChat:inContentMessage.chat];
			return nil;
		}
	} else if ([text hasPrefix:@"//"]) {
		message = [message attributedSubstringFromRange:NSMakeRange(1, message.length - 1)];
	}

	// IRC has no link titles; send "title (url)" so the address survives.
	return [FDIRCFormatting IRCStringFromAttributedString:[message attributedStringByConvertingLinksToURLStrings]];
}

- (BOOL)sendMessageObject:(AIContentMessage *)inMessageObject
{
	if (!_session.registered) return NO;
	NSString *text = inMessageObject.encodedMessage;
	if (!text.length) return NO;

	BOOL action = NO;
	if ([text rangeOfString:@"/me " options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location != NSNotFound) {
		action = YES;
		text = [text substringFromIndex:4];
	}
	NSString *target = [self targetForChat:inMessageObject.chat];
	[_session sendMessage:text to:target action:action notice:NO];
	[self noteSeen:target date:inMessageObject.date msgid:nil];
	// The server gets the password; the view, the transcript and the search index get the message without it,
	// since the content is shown and logged only after this returns.
	NSString *hidden = action ? nil : FDIRCServicesTextHidingSecrets(target, text);
	if (hidden) inMessageObject.message = [[NSAttributedString alloc] initWithString:hidden];
	return YES;
}

- (void)sendTypingObject:(AIContentTyping *)inTypingObject
{
	AIChat *chat = inTypingObject.chat;
	if (chat.isGroupChat || !_session.registered) return;
	NSString *state = @"done";
	if (inTypingObject.typingState == AITyping) state = @"active";
	else if (inTypingObject.typingState == AIEnteredText) state = @"paused";
	[_session sendTyping:state to:[self targetForChat:chat]];
}

- (void)sendRawCommand:(NSString *)command
{
	[_session sendLine:command];
}

#pragma mark Receiving messages

- (void)session:(FDIRCSession *)session didReceiveMessage:(FDIRCChatMessage *)message
{
	AIChat *chat;
	AIListContact *other = nil;
	if (message.isChannel) {
		chat = [self existingChatForChannel:message.conversation];
		if (!chat) chat = [self chatForChannel:message.conversation];
	} else {
		other = [self contactForNick:message.conversation];
		chat = [adium.chatController chatWithContact:other];
		[self setTypingState:nil forChat:chat];
	}
	if (!chat) return;

	AIListObject *source;
	AIListObject *destination;
	if (message.isOwn) {
		source = self;
		destination = message.isChannel ? (AIListObject *)self : (AIListObject *)other;
	} else {
		AIListContact *sender = [self contactForNick:message.nick];
		if (message.user.length && message.host.length) {
			[sender setValue:[NSString stringWithFormat:@"%@@%@", message.user, message.host] forProperty:@"User Host" notify:NotifyLater];
		}
		source = sender;
		destination = self;
	}

	NSMutableAttributedString *body = [[FDIRCFormatting attributedStringFromIRCString:message.text baseFont:[self incomingFont]] mutableCopy];
	if (message.isAction) {
		[body insertAttributedString:[[NSAttributedString alloc] initWithString:@"/me "] atIndex:0];
	} else if (message.statusPrefix.length) {
		[body insertAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"[%@%@] ", message.statusPrefix, message.conversation]] atIndex:0];
	}

	AIContentMessage *content = [AIContentMessage messageInChat:chat
	                                                 withSource:source
	                                                destination:destination
	                                                       date:message.date
	                                                    message:body
	                                                  autoreply:NO];
	if (message.isNotice) [content addDisplayClass:@"irc-notice"];
	if (message.isHistory) {
		[content addDisplayClass:@"history"];
		// Replayed history is shown and logged, but it raises no alerts and plays no sounds.
		content.trackContent = NO;
	}
	[adium.contentController receiveContentObject:content];

	if (message.isHistory && !message.isOwn && chat != adium.interfaceController.activeChat) {
		NSDate *marker = _readMarkers[[self foldedName:message.conversation]];
		if (!marker || [message.date compare:marker] == NSOrderedDescending) [chat incrementUnviewedContentCount];
	}
	[self noteSeen:message.conversation date:message.date msgid:message.msgid];
}

/// The default message font: message styles show their own font in its place.
- (NSFont *)incomingFont
{
	static NSFont *font;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		font = [[adium.preferenceController defaultPreferenceForKey:KEY_FORMATTING_FONT group:PREF_GROUP_FORMATTING object:nil] representedFont];
		if (!font) font = [NSFont fontWithName:@"Helvetica" size:12] ?: [NSFont systemFontOfSize:12];
	});
	return font;
}

- (void)setTypingState:(NSNumber *)state forChat:(AIChat *)chat
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearTypingInChat:) object:chat];
	[chat setValue:state forProperty:KEY_TYPING notify:NotifyNow];
	if (state) [self performSelector:@selector(clearTypingInChat:) withObject:chat afterDelay:FDTypingTimeout];
}

- (void)clearTypingInChat:(AIChat *)chat
{
	[chat setValue:nil forProperty:KEY_TYPING notify:NotifyNow];
}

#pragma mark Displaying events

- (void)showEvent:(NSString *)text inChat:(AIChat *)chat type:(NSString *)type date:(NSDate *)date
{
	if (!chat || !text.length) return;
	AIContentEvent *event = [AIContentEvent eventInChat:chat
	                                         withSource:nil
	                                        destination:self
	                                               date:date ?: [NSDate date]
	                                            message:[[NSAttributedString alloc] initWithString:[FDIRCFormatting strippedString:text]]
	                                           withType:type];
	[adium.contentController receiveContentObject:event];
}

- (AIChat *)consoleChat:(BOOL)create
{
	NSString *name = _session.networkName ?: self.host;
	AIListContact *server = [self contactWithUID:[name lowercaseString]];
	[server setFormattedUID:name notify:NotifyLater];
	AIChat *chat = [adium.chatController existingChatWithContact:server];
	if (!chat && create) chat = [adium.chatController chatWithContact:server];
	return chat;
}

/// Where a reply to something the user asked for belongs: the chat it was asked in, the active chat, or the server chat.
- (AIChat *)replyChat
{
	if (_replyChat && _replyChat.isOpen && -[_replyChatDate timeIntervalSinceNow] < FDReplyChatLifetime) return _replyChat;
	AIChat *active = adium.interfaceController.activeChat;
	if (active.account == self) return active;
	return [self consoleChat:YES];
}

- (void)showReply:(NSString *)text type:(NSString *)type
{
	[self showEvent:text inChat:[self replyChat] type:type date:nil];
}

#pragma mark Receiving events

/// A chat whose members are about to change. While lines that arrived together are handled, its member
/// list waits for all of them and then updates once: a netsplit's hundreds of quits, or a burst of joins,
/// resort and redraw a channel of thousands once instead of once each.
- (nullable AIChat *)chatChangingMembers:(nullable AIChat *)chat
{
	if (!chat || !_session.handlingReceivedLines) return chat;
	if (!_chatsChangingMembers) _chatsChangingMembers = [NSMutableArray array];
	if ([_chatsChangingMembers indexOfObjectIdenticalTo:chat] == NSNotFound) {
		[_chatsChangingMembers addObject:chat];
		[chat beginParticipantChanges];
	}
	return chat;
}

- (void)finishMemberChanges
{
	NSArray<AIChat *> *chats = _chatsChangingMembers;
	_chatsChangingMembers = nil;
	for (AIChat *chat in chats) [chat endParticipantChanges];
}

- (void)sessionDidHandleReceivedLines:(FDIRCSession *)session
{
	[self finishMemberChanges];
}

- (void)session:(FDIRCSession *)session didReceiveEvent:(FDIRCEvent *)event
{
	if (session != _session) return;

	switch (event.type) {
		case FDIRCEventJoin: [self handleJoin:event]; break;
		case FDIRCEventPart: [self handlePart:event]; break;
		case FDIRCEventKick: [self handleKick:event]; break;
		case FDIRCEventQuit: [self handleQuit:event]; break;
		case FDIRCEventNick:
		case FDIRCEventOwnNick: [self handleNick:event]; break;
		case FDIRCEventTopic: [self handleTopic:event]; break;
		case FDIRCEventNames: [self handleNames:event]; break;
		case FDIRCEventMode: [self handleMode:event]; break;
		case FDIRCEventMemberChanged:
		case FDIRCEventAway: [self handleMemberChange:event]; break;
		case FDIRCEventInvite: [self handleInvite:event]; break;
		case FDIRCEventError: [self handleError:event]; break;
		case FDIRCEventNotice: [self handleServerNotice:event]; break;
		case FDIRCEventInfo: [self handleInfo:event]; break;
		case FDIRCEventWhois: [self handleWhois:event]; break;
		case FDIRCEventChannelList: [[FDIRCChannelListWindowController controllerForAccount:self] addEntries:event.entries complete:event.flag]; break;
		case FDIRCEventCTCPReply:
			[self showReply:[NSString stringWithFormat:AILocalizedString(@"CTCP %@ reply from %@: %@", nil), event.numeric, event.nick, event.text ?: @""] type:@"irc-ctcp"];
			break;
		case FDIRCEventReadMarker: [self handleReadMarker:event]; break;
		case FDIRCEventMonitor: [self handleMonitor:event]; break;
		case FDIRCEventTyping: [self handleTyping:event]; break;
		case FDIRCEventDCCRefused:
			[self showReply:[NSString stringWithFormat:AILocalizedString(@"%@ offered a direct connection (DCC). Fadim does not accept DCC, so it was ignored.", nil), event.nick] type:@"irc-dcc"];
			break;
	}
}

- (void)handleJoin:(FDIRCEvent *)event
{
	if (event.isSelf) {
		AIChat *chat = [self existingChatForChannel:event.channel] ?: [self chatForChannel:event.channel];
		if (!chat) return;
		chat.displayName = event.channel;
		[_closingChannels removeObject:[self foldedName:event.channel]];
		BOOL rejoining = [chat boolValueForProperty:@"Rejoining Chat"];
		[adium.interfaceController openChat:chat];
		if (rejoining) {
			[self displayYouHaveConnectedInChat:chat];
			[chat setValue:nil forProperty:@"Rejoining Chat" notify:NotifyNever];
		}
		[chat setValue:@YES forProperty:@"accountJoined" notify:NotifyNow];
		return;
	}

	AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:event.channel]];
	if (!chat) return;
	if (!event.isHistory) {
		AIListContact *contact = [self contactForNick:event.nick];
		NSString *user = event.info[@"user"], *host = event.info[@"host"], *realname = event.info[@"realname"];
		if (user.length && host.length) [contact setValue:[NSString stringWithFormat:@"%@@%@", user, host] forProperty:@"User Host" notify:NotifyLater];
		if (realname.length) [contact setValue:realname forProperty:@"Real Name" notify:NotifyLater];
		[contact setOnline:YES notify:NotifyNever silently:YES];
		[chat addParticipatingListObject:contact notify:YES];
		[chat setFlags:AIGroupChatNone forContact:contact];
		[contact notifyOfChangedPropertiesSilently:YES];
	}
	if (chat.showJoinLeave) {
		NSString *user = event.info[@"user"], *host = event.info[@"host"];
		NSString *mask = (user.length && host.length) ? [NSString stringWithFormat:@" (%@@%@)", user, host] : @"";
		[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@%@ joined %@", nil), event.nick, mask, event.channel]
		         inChat:chat type:@"irc-join" date:event.date];
	}
}

- (void)removeNick:(NSString *)nick fromChat:(AIChat *)chat
{
	AIListContact *contact = [self existingContactForNick:nick];
	if (!contact) return;
	[chat removeObject:contact];
	if (contact.isStranger && ![adium.chatController allGroupChatsContainingContact:contact.parentContact].count &&
	    [adium.chatController existingChatWithContact:contact.parentContact]) {
		// Still in a private chat, but no longer anywhere we can see them: their state is unknown.
		[contact setStatusWithName:nil statusType:AIOfflineStatusType notify:NotifyLater];
		[contact setValue:nil forProperty:@"isOnline" notify:NotifyLater];
		[contact notifyOfChangedPropertiesSilently:NO];
	}
}

- (void)handlePart:(FDIRCEvent *)event
{
	AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:event.channel]];
	if (!chat) return;
	NSString *reason = event.text.length ? [NSString stringWithFormat:@" (%@)", event.text] : @"";

	if (event.isSelf) {
		[chat setValue:nil forProperty:@"accountJoined" notify:NotifyNow];
		[chat removeAllParticipatingContactsSilently];
		NSString *key = [self foldedName:event.channel];
		if ([_closingChannels containsObject:key]) {
			[_closingChannels removeObject:key];
			if (chat.isOpen) [adium.interfaceController closeChat:chat];
		} else {
			[self showEvent:[NSString stringWithFormat:AILocalizedString(@"You left %@%@", nil), event.channel, reason] inChat:chat type:@"irc-part" date:event.date];
		}
		return;
	}
	if (!event.isHistory) [self removeNick:event.nick fromChat:chat];
	if (chat.showJoinLeave) {
		[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@ left %@%@", nil), event.nick, event.channel, reason] inChat:chat type:@"irc-part" date:event.date];
	}
}

- (void)handleKick:(FDIRCEvent *)event
{
	AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:event.channel]];
	if (!chat) return;
	NSString *reason = event.text.length ? [NSString stringWithFormat:@" (%@)", event.text] : @"";
	if (event.isSelf) {
		[chat setValue:nil forProperty:@"accountJoined" notify:NotifyNow];
		[chat removeAllParticipatingContactsSilently];
		[self showEvent:[NSString stringWithFormat:AILocalizedString(@"You were kicked from %@ by %@%@", nil), event.channel, event.nick ?: @"?", reason]
		         inChat:chat type:@"irc-kick" date:event.date];
		return;
	}
	if (!event.isHistory) [self removeNick:event.otherNick fromChat:chat];
	[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@ was kicked by %@%@", nil), event.otherNick, event.nick ?: @"?", reason]
	         inChat:chat type:@"irc-kick" date:event.date];
}

- (void)handleQuit:(FDIRCEvent *)event
{
	NSString *reason = event.text.length ? [NSString stringWithFormat:@" (%@)", event.text] : @"";
	NSString *text = [NSString stringWithFormat:AILocalizedString(@"%@ quit%@", nil), event.nick, reason];
	for (NSString *channel in event.channels) {
		AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:channel]];
		if (!chat) continue;
		if (!event.isHistory) [self removeNick:event.nick fromChat:chat];
		if (chat.showJoinLeave) [self showEvent:text inChat:chat type:@"irc-quit" date:event.date];
	}
	AIListContact *contact = [self existingContactForNick:event.nick];
	AIChat *privateChat = contact ? [adium.chatController existingChatWithContact:contact] : nil;
	if (privateChat) [self showEvent:text inChat:privateChat type:@"irc-quit" date:event.date];
}

- (void)handleNick:(FDIRCEvent *)event
{
	NSString *oldNick = event.nick, *newNick = event.otherNick;
	NSString *text = event.isSelf ? [NSString stringWithFormat:AILocalizedString(@"You are now known as %@", nil), newNick]
	                              : [NSString stringWithFormat:AILocalizedString(@"%@ is now known as %@", nil), oldNick, newNick];

	AIListContact *contact = [self existingContactForNick:oldNick];
	NSString *newUID = [[self foldedName:newNick] compactedString];
	if (!event.isHistory) {
		for (NSString *channel in event.channels) {
			[[self existingChatForChannel:channel] removeSavedValuesForContactUID:contact.UID ?: [[self foldedName:oldNick] compactedString]];
		}
		if (contact && ![contact.UID isEqualToString:newUID]) {
			[adium.contactController setUID:newUID forContact:contact];
		}
		contact = contact ?: [self contactForNick:newNick];
		[contact setFormattedUID:newNick notify:NotifyNow];
	}

	for (NSString *channel in event.channels) {
		AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:channel]];
		if (!chat) continue;
		if (!event.isHistory) {
			FDIRCMember *member = [_session channelNamed:channel].members[[self foldedName:newNick]];
			[chat setFlags:[self flagsForModes:member.modes away:member.away] forContact:contact];
			[chat participantsChanged];
		}
		if (chat.showJoinLeave || event.isSelf) [self showEvent:text inChat:chat type:@"irc-nick" date:event.date];
	}
	AIChat *privateChat = contact ? [adium.chatController existingChatWithContact:contact] : nil;
	if (privateChat && !event.isSelf) [self showEvent:text inChat:privateChat type:@"irc-nick" date:event.date];
	if (event.isSelf) {
		[self setValue:newNick forProperty:@"Display Name" notify:NotifyNow];
	}
}

- (void)handleTopic:(FDIRCEvent *)event
{
	AIChat *chat = [self existingChatForChannel:event.channel];
	if (!chat) return;
	if (event.isInitial && event.flag) {
		// Who set the topic and when; the topic itself is already showing.
		if (event.nick) [chat setValue:[self contactForNick:event.nick] forProperty:KEY_TOPIC_SETTER notify:NotifyNow];
		return;
	}
	[chat updateTopic:event.text ?: @"" withSource:event.nick ? [self contactForNick:event.nick] : nil];

	// A change made while we are in the channel also shows in the conversation, as Adium always did.
	if (!event.isInitial && !event.isHistory && event.nick) {
		NSString *line = event.text.length
			? [NSString stringWithFormat:AILocalizedString(@"%@ changed the topic to: %@", "IRC topic change: nick, topic"), event.nick, event.text]
			: [NSString stringWithFormat:AILocalizedString(@"%@ cleared the topic", "IRC topic removed: nick"), event.nick];
		[self showEvent:line inChat:chat type:@"irc-topic" date:event.date];
	}
}

- (void)handleNames:(FDIRCEvent *)event
{
	AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:event.channel]];
	FDIRCChannel *channel = [_session channelNamed:event.channel];
	if (!chat || !channel) return;

	[[AIContactObserverManager sharedManager] delayListObjectNotifications];
	NSMutableArray *contacts = [NSMutableArray arrayWithCapacity:channel.members.count];
	for (FDIRCMember *member in channel.members.allValues) {
		AIListContact *contact = [self contactForNick:member.nick];
		[contact setOnline:YES notify:NotifyNever silently:YES];
		if (member.user.length && member.host.length) {
			[contact setValue:[NSString stringWithFormat:@"%@@%@", member.user, member.host] forProperty:@"User Host" notify:NotifyNever];
		}
		[contacts addObject:contact];
	}
	[chat removeAllParticipatingContactsSilently];
	[chat addParticipatingListObjects:contacts notify:NO];
	for (FDIRCMember *member in channel.members.allValues) {
		[chat setFlags:[self flagsForModes:member.modes away:member.away] forContact:[self contactForNick:member.nick]];
	}
	[[AIContactObserverManager sharedManager] endListObjectNotificationsDelay];
	[chat participantsChanged];
}

- (void)handleMode:(FDIRCEvent *)event
{
	AIChat *chat = [self chatChangingMembers:[self existingChatForChannel:event.channel]];
	if (!chat) return;
	if (!event.isHistory && event.channels.count) {
		FDIRCChannel *channel = [_session channelNamed:event.channel];
		for (NSString *nick in event.channels) {
			FDIRCMember *member = channel.members[[self foldedName:nick]];
			AIListContact *contact = [self existingContactForNick:nick];
			if (member && contact) [chat setFlags:[self flagsForModes:member.modes away:member.away] forContact:contact];
		}
		[chat participantsChanged];
	}
	[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@ sets mode %@", nil), event.nick ?: @"?", event.text]
	         inChat:chat type:@"irc-mode" date:event.date];
}

- (void)handleMemberChange:(FDIRCEvent *)event
{
	AIListContact *contact = [self existingContactForNick:event.nick];
	if (!contact) {
		if (event.type == FDIRCEventAway && event.isInitial && event.text) {
			[self showReply:[NSString stringWithFormat:AILocalizedString(@"%@ is away: %@", nil), event.nick, event.text] type:@"irc-away"];
		}
		return;
	}
	if (event.type == FDIRCEventAway) {
		if (event.isInitial) {
			// The away reply to a message or WHOIS: show it where the conversation is.
			AIChat *chat = [adium.chatController existingChatWithContact:contact];
			[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@ is away: %@", nil), event.nick, event.text ?: @""]
			         inChat:chat ?: [self replyChat] type:@"irc-away" date:nil];
		}
		[contact setStatusWithName:nil statusType:event.text ? AIAwayStatusType : AIAvailableStatusType notify:NotifyLater];
		if (event.text) [contact setStatusMessage:[[NSAttributedString alloc] initWithString:event.text] notify:NotifyLater];
		else [contact setStatusMessage:nil notify:NotifyLater];
	}
	for (NSString *name in event.channels) {
		AIChat *chat = [self existingChatForChannel:name];
		FDIRCMember *member = [_session channelNamed:name].members[[self foldedName:event.nick]];
		if (!chat || !member) continue;
		if (member.user.length && member.host.length) {
			[contact setValue:[NSString stringWithFormat:@"%@@%@", member.user, member.host] forProperty:@"User Host" notify:NotifyLater];
		}
		if (member.realname.length) [contact setValue:member.realname forProperty:@"Real Name" notify:NotifyLater];
		[chat setFlags:[self flagsForModes:member.modes away:member.away] forContact:contact];
	}
	[contact notifyOfChangedPropertiesSilently:YES];
}

- (void)handleInvite:(FDIRCEvent *)event
{
	if (!event.isSelf) {
		AIChat *chat = [self existingChatForChannel:event.channel];
		[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%@ invited %@ to %@", nil), event.nick, event.otherNick, event.channel]
		         inChat:chat type:@"irc-invite" date:nil];
		return;
	}
	NSAlert *alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:AILocalizedString(@"%@ invites you to join %@", nil), event.nick ?: @"?", event.channel];
	alert.informativeText = [NSString stringWithFormat:AILocalizedString(@"On %@.", nil), self.explicitFormattedUID];
	[alert addButtonWithTitle:AILocalizedString(@"Join", nil)];
	[alert addButtonWithTitle:AILocalizedString(@"Ignore", nil)];
	NSString *channel = event.channel;
	__weak ESIRCAccount *weakSelf = self;
	// Ask after this event finishes; a modal alert inside the network callback would stall the session.
	dispatch_async(dispatch_get_main_queue(), ^{
		if ([alert runModal] == NSAlertFirstButtonReturn && weakSelf.online) [weakSelf chatForChannel:channel];
	});
}

- (void)handleError:(FDIRCEvent *)event
{
	AIChat *chat = event.channel ? [self existingChatForChannel:event.channel] : nil;
	NSString *subject = event.channel ?: event.nick;
	NSString *text = subject ? [NSString stringWithFormat:@"%@: %@", subject, event.text ?: @""] : (event.text ?: @"");

	if (event.flag && chat && ![chat boolValueForProperty:@"accountJoined"]) {
		// Joining failed: say why, then drop the chat that was waiting for the join.
		NSString *channelName = event.channel;
		[adium.interfaceController handleErrorMessage:[NSString stringWithFormat:AILocalizedString(@"Could not join %@", nil), channelName]
		                              withDescription:event.text ?: @""];
		if (!chat.isOpen) [adium.chatController accountDidCloseChat:chat];
		else [self showEvent:text inChat:chat type:@"irc-error" date:nil];
		return;
	}
	[self showEvent:text inChat:chat ?: [self replyChat] type:@"irc-error" date:nil];
}

- (void)handleServerNotice:(FDIRCEvent *)event
{
	AIChat *console = [self consoleChat:NO];
	if (console && !event.isHistory) {
		[self showEvent:[NSString stringWithFormat:@"-%@- %@", event.nick ?: self.host, event.text] inChat:console type:@"irc-notice" date:event.date];
	}
}

- (void)handleInfo:(FDIRCEvent *)event
{
	// Replies to commands the user typed (MOTD, mode queries, LIST errors…); routine numerics stay in the log.
	if (_replyChat && -[_replyChatDate timeIntervalSinceNow] < FDReplyChatLifetime) {
		AIChat *chat = event.channel ? ([self existingChatForChannel:event.channel] ?: [self replyChat]) : [self replyChat];
		[self showEvent:event.text inChat:chat type:@"irc-info" date:nil];
	}
}

- (void)handleWhois:(FDIRCEvent *)event
{
	NSDictionary *info = event.info;
	AIListContact *contact = [self existingContactForNick:event.nick];
	if (contact) {
		if (info[@"user"] && info[@"host"]) [contact setValue:[NSString stringWithFormat:@"%@@%@", info[@"user"], info[@"host"]] forProperty:@"User Host" notify:NotifyLater];
		if (info[@"realname"]) [contact setValue:info[@"realname"] forProperty:@"Real Name" notify:NotifyLater];
		[contact notifyOfChangedPropertiesSilently:YES];
	}

	NSMutableArray *lines = [NSMutableArray array];
	if (!info[@"user"]) {
		[lines addObject:[NSString stringWithFormat:AILocalizedString(@"%@ is not on IRC", nil), event.nick]];
	} else {
		[lines addObject:[NSString stringWithFormat:@"%@ (%@@%@): %@", info[@"nick"], info[@"user"], info[@"host"], info[@"realname"] ?: @""]];
		if (info[@"account"]) [lines addObject:[NSString stringWithFormat:AILocalizedString(@"Logged in as %@", nil), info[@"account"]]];
		if (info[@"channels"]) [lines addObject:[NSString stringWithFormat:AILocalizedString(@"Channels: %@", nil), info[@"channels"]]];
		if (info[@"server"]) [lines addObject:[NSString stringWithFormat:AILocalizedString(@"Server: %@ (%@)", nil), info[@"server"], info[@"serverInfo"] ?: @""]];
		if (info[@"secure"]) [lines addObject:AILocalizedString(@"Connected over TLS", nil)];
		if (info[@"operator"]) [lines addObject:info[@"operator"]];
		if (info[@"idle"]) {
			NSInteger idle = [info[@"idle"] integerValue];
			[lines addObject:[NSString stringWithFormat:AILocalizedString(@"Idle %ld:%02ld:%02ld", nil), (long)(idle / 3600), (long)(idle / 60 % 60), (long)(idle % 60)]];
		}
		for (NSString *other in info[@"other"]) [lines addObject:other];
	}
	[self showReply:[lines componentsJoinedByString:@"\n"] type:@"irc-whois"];
}

- (void)handleReadMarker:(FDIRCEvent *)event
{
	NSString *key = [self foldedName:event.channel];
	NSDate *existing = _readMarkers[key];
	if (existing && [event.date compare:existing] != NSOrderedDescending) return;
	_readMarkers[key] = event.date;

	// Read on another device: clear the unread count when nothing newer arrived since.
	AIChat *chat = [_session isChannelName:event.channel] ? [self existingChatForChannel:event.channel]
	                                                     : [adium.chatController existingChatWithContact:[self existingContactForNick:event.channel]];
	NSDate *seen = _lastSeen[key];
	if (chat && (!seen || [seen compare:event.date] != NSOrderedDescending)) [chat clearUnviewedContentCount];
}

- (void)handleTyping:(FDIRCEvent *)event
{
	if ([_session isChannelName:event.channel]) return;
	AIListContact *contact = [self existingContactForNick:event.nick];
	AIChat *chat = contact ? [adium.chatController existingChatWithContact:contact] : nil;
	if (!chat) return;
	NSNumber *state = nil;
	if ([event.text isEqualToString:@"active"]) state = @(AITyping);
	else if ([event.text isEqualToString:@"paused"]) state = @(AIEnteredText);
	[self setTypingState:state forChat:chat];
}

#pragma mark Contact list (kept locally, presence through MONITOR)

- (NSMutableDictionary *)storedContacts
{
	NSDictionary *stored = [self preferenceForKey:KEY_IRC_CONTACTS group:GROUP_ACCOUNT_STATUS];
	return [stored isKindOfClass:[NSDictionary class]] ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}

- (void)saveStoredContacts:(NSDictionary *)contacts
{
	[self setPreference:contacts forKey:KEY_IRC_CONTACTS group:GROUP_ACCOUNT_STATUS];
}

- (void)didConnect
{
	[super didConnect];
	[self setLastDisconnectionError:nil];

	// Put the saved contacts back in the list; the server only reports whether they are online.
	[[AIContactObserverManager sharedManager] delayListObjectNotifications];
	[[self storedContacts] enumerateKeysAndObjectsUsingBlock:^(NSString *uid, NSArray *groups, BOOL *stop) {
		AIListContact *contact = [self contactWithUID:uid];
		for (NSString *group in groups) [contact addRemoteGroupName:group];
	}];
	[[AIContactObserverManager sharedManager] endListObjectNotificationsDelay];
}

- (void)monitorListedContacts
{
	NSMutableArray *nicks = [NSMutableArray array];
	for (NSString *uid in [self storedContacts]) {
		AIListContact *contact = [self contactWithUID:uid];
		[nicks addObject:contact.formattedUID ?: uid];
	}
	[_session monitorNicks:nicks];
}

- (void)handleMonitor:(FDIRCEvent *)event
{
	for (NSString *nick in event.channels) {
		AIListContact *contact = [self contactForNick:nick];
		[contact setOnline:event.flag notify:NotifyLater silently:NO];
		if (event.flag) [contact setStatusWithName:nil statusType:AIAvailableStatusType notify:NotifyLater];
		[contact notifyOfChangedPropertiesSilently:NO];
	}
}

- (BOOL)contactListEditable
{
	return YES;
}

- (void)addContact:(AIListContact *)contact toGroup:(AIListGroup *)group
{
	NSMutableDictionary *contacts = [self storedContacts];
	NSMutableArray *groups = [contacts[contact.UID] mutableCopy] ?: [NSMutableArray array];
	if (![groups containsObject:group.UID]) [groups addObject:group.UID];
	contacts[contact.UID] = groups;
	[self saveStoredContacts:contacts];
	[contact addRemoteGroupName:group.UID];
	[_session monitorNicks:@[contact.formattedUID ?: contact.UID]];
}

- (void)removeContacts:(NSArray *)objects fromGroups:(NSArray *)groups
{
	NSMutableDictionary *contacts = [self storedContacts];
	for (AIListContact *contact in objects) {
		NSMutableArray *remaining = [contacts[contact.UID] mutableCopy] ?: [NSMutableArray array];
		for (AIListGroup *group in groups) {
			[remaining removeObject:group.UID];
			[contact removeRemoteGroupName:group.UID];
		}
		if (remaining.count) {
			contacts[contact.UID] = remaining;
		} else {
			[contacts removeObjectForKey:contact.UID];
			[_session unmonitorNicks:@[contact.formattedUID ?: contact.UID]];
		}
	}
	[self saveStoredContacts:contacts];
}

- (void)moveListObjects:(NSArray *)objects fromGroups:(NSSet *)oldGroups toGroups:(NSSet *)groups
{
	NSMutableDictionary *contacts = [self storedContacts];
	for (AIListContact *contact in objects) {
		NSMutableArray *names = [contacts[contact.UID] mutableCopy] ?: [NSMutableArray array];
		for (AIListGroup *group in oldGroups) {
			[names removeObject:group.UID];
			[contact removeRemoteGroupName:group.UID];
		}
		for (AIListGroup *group in groups) {
			if (![names containsObject:group.UID]) [names addObject:group.UID];
			[contact addRemoteGroupName:group.UID];
		}
		contacts[contact.UID] = names;
	}
	[self saveStoredContacts:contacts];
}

- (void)renameGroup:(AIListGroup *)group to:(NSString *)newName
{
	NSMutableDictionary *contacts = [self storedContacts];
	for (NSString *uid in contacts.allKeys) {
		NSMutableArray *names = [contacts[uid] mutableCopy];
		NSUInteger index = [names indexOfObject:group.UID];
		if (index == NSNotFound) continue;
		names[index] = newName;
		contacts[uid] = names;
		AIListContact *contact = [self contactWithUID:uid];
		[contact removeRemoteGroupName:group.UID];
		[contact addRemoteGroupName:newName];
	}
	[self saveStoredContacts:contacts];
}

- (void)deleteGroup:(AIListGroup *)group
{
	NSMutableDictionary *contacts = [self storedContacts];
	for (NSString *uid in contacts.allKeys) {
		NSMutableArray *names = [contacts[uid] mutableCopy];
		[names removeObject:group.UID];
		if (names.count) contacts[uid] = names;
		else [contacts removeObjectForKey:uid];
	}
	[self saveStoredContacts:contacts];
}

#pragma mark Commands

- (void)noteReplyChat:(AIChat *)chat
{
	_replyChat = chat;
	_replyChatDate = [NSDate date];
}

/// Split "word rest of line" into the word and the rest.
static NSArray<NSString *> *FDSplitFirstWord(NSString *text)
{
	text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
	NSRange space = [text rangeOfString:@" "];
	if (space.location == NSNotFound) return @[text, @""];
	return @[[text substringToIndex:space.location],
	         [[text substringFromIndex:space.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
}

- (void)performCommandLine:(NSString *)line inChat:(AIChat *)chat
{
	NSArray *split = FDSplitFirstWord(line);
	NSString *command = [split[0] lowercaseString];
	NSString *rest = split[1];
	NSString *current = chat ? [self targetForChat:chat] : nil;
	NSString *currentChannel = chat.isGroupChat ? current : nil;
	[self noteReplyChat:chat];

	if (!_session.registered && ![command isEqualToString:@"quit"]) {
		[self showEvent:AILocalizedString(@"Not connected.", nil) inChat:chat type:@"irc-error" date:nil];
		return;
	}

	if ([command isEqualToString:@"join"] || [command isEqualToString:@"j"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		NSArray *channels = [parts[0] componentsSeparatedByString:@","];
		NSArray *keys = [parts[1] length] ? [parts[1] componentsSeparatedByString:@","] : @[];
		[channels enumerateObjectsUsingBlock:^(NSString *name, NSUInteger index, BOOL *stop) {
			if (!name.length) return;
			NSString *channel = [self->_session isChannelName:name] ? name : [@"#" stringByAppendingString:name];
			NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:channel forKey:@"channel"];
			if (index < keys.count) info[@"password"] = keys[index];
			AIChat *existing = [self existingChatForChannel:channel];
			if (existing.isOpen) {
				[adium.interfaceController setActiveChat:existing];
				if (![self->_session channelNamed:channel].joined) [self->_session joinChannel:channel key:info[@"password"]];
			} else {
				[adium.chatController chatWithName:channel identifier:nil onAccount:self chatCreationInfo:info];
			}
		}];
	} else if ([command isEqualToString:@"part"] || [command isEqualToString:@"leave"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		NSString *channel = [_session isChannelName:parts[0]] ? parts[0] : currentChannel;
		NSString *reason = [_session isChannelName:parts[0]] ? parts[1] : rest;
		if (!channel) return;
		[_closingChannels addObject:[self foldedName:channel]];
		[_session partChannel:channel reason:reason.length ? reason : nil];
	} else if ([command isEqualToString:@"msg"] || [command isEqualToString:@"query"] || [command isEqualToString:@"q"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		NSString *target = parts[0], *text = parts[1];
		if (!target.length) return;
		if ([_session isChannelName:target] && ![command isEqualToString:@"msg"]) {
			[self performCommandLine:[@"join " stringByAppendingString:target] inChat:chat];
			return;
		}
		if ([_session isChannelName:target]) {
			AIChat *channelChat = [self existingChatForChannel:target];
			if (channelChat.isOpen && text.length) [self sendText:text inChat:channelChat];
			else if (text.length) [_session sendMessage:text to:target action:NO notice:NO];
			return;
		}
		AIChat *privateChat = [adium.chatController chatWithContact:[self contactForNick:target]];
		if ([command isEqualToString:@"msg"] && text.length) {
			[self sendText:text inChat:privateChat];
		} else {
			[adium.interfaceController openChat:privateChat];
			[adium.interfaceController setActiveChat:privateChat];
			if (text.length) [self sendText:text inChat:privateChat];
		}
	} else if ([command isEqualToString:@"notice"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		if ([parts[0] length] && [parts[1] length]) {
			[_session sendMessage:parts[1] to:parts[0] action:NO notice:YES];
			[self showEvent:[NSString stringWithFormat:@"-> -%@- %@", parts[0], parts[1]] inChat:chat type:@"irc-notice" date:nil];
		}
	} else if ([command isEqualToString:@"nick"]) {
		if (rest.length) [_session changeNick:FDSplitFirstWord(rest)[0]];
	} else if ([command isEqualToString:@"topic"] || [command isEqualToString:@"t"]) {
		NSString *channel = currentChannel;
		NSString *text = rest;
		NSArray *parts = FDSplitFirstWord(rest);
		if ([_session isChannelName:parts[0]]) { channel = parts[0]; text = parts[1]; }
		if (!channel) return;
		if (text.length) [_session setTopic:text forChannel:channel];
		else [_session sendCommand:@"TOPIC" params:@[channel]];
	} else if ([command isEqualToString:@"away"]) {
		[_session setAway:rest.length ? rest : AILocalizedString(@"Away", nil)];
	} else if ([command isEqualToString:@"back"]) {
		[_session setAway:nil];
	} else if ([command isEqualToString:@"whois"] || [command isEqualToString:@"wi"]) {
		NSString *nick = rest.length ? FDSplitFirstWord(rest)[0] : (chat.isGroupChat ? nil : current);
		if (nick.length) [_session whois:nick];
	} else if ([command isEqualToString:@"me"]) {
		if (chat && rest.length) [self sendText:[@"/me " stringByAppendingString:rest] inChat:chat];
	} else if ([command isEqualToString:@"op"] || [command isEqualToString:@"deop"] || [command isEqualToString:@"voice"] ||
	           [command isEqualToString:@"devoice"] || [command isEqualToString:@"halfop"] || [command isEqualToString:@"dehalfop"]) {
		if (!currentChannel || !rest.length) return;
		NSString *letter = [command hasSuffix:@"voice"] ? @"v" : ([command hasSuffix:@"halfop"] ? @"h" : @"o");
		NSString *sign = [command hasPrefix:@"de"] ? @"-" : @"+";
		[self applyMode:[sign stringByAppendingString:letter] toNicks:[rest componentsSeparatedByString:@" "] inChannel:currentChannel];
	} else if ([command isEqualToString:@"kick"] || [command isEqualToString:@"k"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		if (currentChannel && [parts[0] length]) {
			[_session sendCommand:@"KICK" params:[parts[1] length] ? @[currentChannel, parts[0], parts[1]] : @[currentChannel, parts[0]]];
		}
	} else if ([command isEqualToString:@"ban"] || [command isEqualToString:@"unban"]) {
		if (!currentChannel || !rest.length) return;
		NSMutableArray *masks = [NSMutableArray array];
		for (NSString *target in [rest componentsSeparatedByString:@" "]) {
			if (target.length) [masks addObject:[self banMaskForTarget:target]];
		}
		[self applyMode:[command isEqualToString:@"ban"] ? @"+b" : @"-b" toNicks:masks inChannel:currentChannel];
	} else if ([command isEqualToString:@"invite"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		NSString *channel = [parts[1] length] ? parts[1] : currentChannel;
		if ([parts[0] length] && channel) [_session sendCommand:@"INVITE" params:@[parts[0], channel]];
	} else if ([command isEqualToString:@"mode"] || [command isEqualToString:@"m"]) {
		NSArray *words = [rest componentsSeparatedByString:@" "];
		if (!rest.length && currentChannel) [_session sendCommand:@"MODE" params:@[currentChannel]];
		else if (rest.length && ([_session isChannelName:words[0]] || [self isOwnNick:words[0]])) [_session sendLine:[@"MODE " stringByAppendingString:rest]];
		else if (rest.length && currentChannel) [_session sendLine:[NSString stringWithFormat:@"MODE %@ %@", currentChannel, rest]];
	} else if ([command isEqualToString:@"umode"]) {
		[_session sendLine:[NSString stringWithFormat:@"MODE %@ %@", _session.nickname, rest]];
	} else if ([command isEqualToString:@"ctcp"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		NSArray *inner = FDSplitFirstWord(parts[1]);
		if ([parts[0] length] && [inner[0] length]) [_session sendCTCP:inner[0] argument:[inner[1] length] ? inner[1] : nil to:parts[0]];
	} else if ([command isEqualToString:@"ping"]) {
		NSString *target = rest.length ? FDSplitFirstWord(rest)[0] : (chat.isGroupChat ? nil : current);
		if (target) [_session sendCTCP:@"PING" argument:[NSString stringWithFormat:@"%.3f", [NSDate date].timeIntervalSince1970] to:target];
	} else if ([command isEqualToString:@"version"]) {
		NSString *target = rest.length ? FDSplitFirstWord(rest)[0] : (chat.isGroupChat ? nil : current);
		if (target) [_session sendCTCP:@"VERSION" argument:nil to:target];
	} else if ([command isEqualToString:@"list"]) {
		[self requestChannelList:rest];
	} else if ([command isEqualToString:@"names"]) {
		NSString *channel = rest.length ? rest : currentChannel;
		FDIRCChannel *state = channel ? [_session channelNamed:channel] : nil;
		if (state.joined) {
			NSArray *nicks = [[state.members.allValues valueForKey:@"nick"] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
			[self showEvent:[NSString stringWithFormat:AILocalizedString(@"%lu people in %@: %@", nil), (unsigned long)nicks.count, state.name, [nicks componentsJoinedByString:@" "]]
			         inChat:chat type:@"irc-info" date:nil];
		} else if (channel) {
			[_session sendCommand:@"NAMES" params:@[channel]];
		}
	} else if ([command isEqualToString:@"motd"]) {
		[_session requestMOTD];
	} else if ([command isEqualToString:@"monitor"]) {
		NSArray *parts = FDSplitFirstWord(rest);
		if ([parts[0] isEqualToString:@"+"]) [_session monitorNicks:[parts[1] componentsSeparatedByString:@","]];
		else if ([parts[0] isEqualToString:@"-"]) [_session unmonitorNicks:[parts[1] componentsSeparatedByString:@","]];
		else [_session sendLine:[@"MONITOR " stringByAppendingString:rest]];
	} else if ([command isEqualToString:@"quote"] || [command isEqualToString:@"raw"]) {
		if (rest.length) [_session sendLine:rest];
	} else if ([command isEqualToString:@"quit"]) {
		// The reason is for this quit only; the account keeps its own quit message.
		_nextQuitMessage = rest.length ? rest : nil;
		[self setShouldBeOnline:NO];
	} else if ([command isEqualToString:@"clear"]) {
		// Handled by the message view; nothing goes to the server.
	} else {
		// Unknown here: let the server decide (services aliases such as /ns, /cs, /hs).
		[_session sendLine:line];
	}
}

- (void)sendText:(NSString *)text inChat:(AIChat *)chat
{
	AIContentMessage *message = [AIContentMessage messageInChat:chat
	                                                 withSource:self
	                                                destination:chat.isGroupChat ? (AIListObject *)self : chat.listObject
	                                                       date:[NSDate date]
	                                                    message:[[NSAttributedString alloc] initWithString:text]
	                                                  autoreply:NO];
	[adium.contentController sendContentObject:message];
}

- (NSString *)banMaskForTarget:(NSString *)target
{
	if ([target rangeOfString:@"!"].location != NSNotFound || [target rangeOfString:@"@"].location != NSNotFound) return target;
	AIListContact *contact = [self existingContactForNick:target];
	NSString *userHost = [contact valueForProperty:@"User Host"];
	NSRange at = [userHost rangeOfString:@"@"];
	if (at.location != NSNotFound) return [@"*!*@" stringByAppendingString:[userHost substringFromIndex:at.location + 1]];
	return [target stringByAppendingString:@"!*@*"];
}

/// Apply one mode to several nicks, a few per MODE line as servers allow.
- (void)applyMode:(NSString *)mode toNicks:(NSArray<NSString *> *)nicks inChannel:(NSString *)channel
{
	NSInteger perLine = [_session.isupport[@"MODES"] integerValue] ?: 3;
	NSString *sign = [mode substringToIndex:1], *letter = [mode substringFromIndex:1];
	NSMutableArray *batch = [NSMutableArray array];
	for (NSString *nick in nicks) {
		if (!nick.length) continue;
		[batch addObject:nick];
		if ((NSInteger)batch.count == perLine) {
			[_session sendLine:[NSString stringWithFormat:@"MODE %@ %@%@ %@", channel, sign, [@"" stringByPaddingToLength:batch.count withString:letter startingAtIndex:0], [batch componentsJoinedByString:@" "]]];
			[batch removeAllObjects];
		}
	}
	if (batch.count) {
		[_session sendLine:[NSString stringWithFormat:@"MODE %@ %@%@ %@", channel, sign, [@"" stringByPaddingToLength:batch.count withString:letter startingAtIndex:0], [batch componentsJoinedByString:@" "]]];
	}
}

- (void)openLinkTarget:(NSString *)target isNick:(BOOL)isNick key:(NSString *)key
{
	AIChat *chat;
	if (isNick) {
		chat = [adium.chatController chatWithContact:[self contactForNick:target]];
	} else {
		chat = [self existingChatForChannel:target];
		if (!chat) {
			NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:target forKey:@"channel"];
			if (key) info[@"password"] = key;
			chat = [adium.chatController chatWithName:target identifier:nil onAccount:self chatCreationInfo:info];
		} else if (_session.registered && ![_session channelNamed:target].joined) {
			[_session joinChannel:target key:key];
		}
	}
	[adium.interfaceController openChat:chat];
	[adium.interfaceController setActiveChat:chat];
}

- (void)requestChannelList:(NSString *)filter
{
	if (!_session.registered) return;
	FDIRCChannelListWindowController *controller = [FDIRCChannelListWindowController controllerForAccount:self];
	[controller beginLoading];
	// A typed /list shows the list it asks for; loading first keeps the window from asking again.
	if (!controller.window.isVisible) [controller showWindow:nil];
	[_session requestChannelList:filter.length ? filter : nil];
}

#pragma mark Server contacts (NickServ, ChanServ)

/*!
 * @brief Identify to services with a password, for networks without SASL.
 */
- (void)identifyForName:(NSString *)name password:(NSString *)inPassword
{
	NSString *host = self.host ?: @"";
	if ([host rangeOfString:@"quakenet" options:NSCaseInsensitiveSearch].location != NSNotFound) {
		[_session sendCommand:@"PRIVMSG" params:@[@"Q@CServe.quakenet.org", [NSString stringWithFormat:@"AUTH %@ %@", name, inPassword]]];
	} else if ([host rangeOfString:@"undernet" options:NSCaseInsensitiveSearch].location != NSNotFound) {
		[_session sendCommand:@"PRIVMSG" params:@[@"X@channels.undernet.org", [NSString stringWithFormat:@"LOGIN %@ %@", name, inPassword]]];
	} else if ([host rangeOfString:@"gamesurge" options:NSCaseInsensitiveSearch].location != NSNotFound) {
		[_session sendCommand:@"PRIVMSG" params:@[@"AuthServ@Services.GameSurge.net", [NSString stringWithFormat:@"AUTH %@ %@", name, inPassword]]];
	} else {
		[_session sendCommand:@"PRIVMSG" params:@[@"NickServ", [@"IDENTIFY " stringByAppendingString:inPassword]]];
	}
}

#pragma mark Action Menu

- (NSMenu *)actionMenuForChat:(AIChat *)chat
{
	NSArray *listObjects = chat.chatContainer.messageViewController.selectedListObjects;
	AIListObject *listObject = listObjects.count ? listObjects[0] : nil;

	NSMenu *menu = [adium.menuController contextualMenuWithLocations:@[@(Context_Contact_GroupChat_ParticipantAction), @(Context_Contact_Manage)]
	                                                   forListObject:listObject
	                                                          inChat:chat];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:AILocalizedString(@"Get Info (WHOIS)", nil) target:self action:@selector(whoisSelected) keyEquivalent:@"" tag:AIRequiresNoLevel];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:AILocalizedString(@"Op", nil) target:self action:@selector(op) keyEquivalent:@"" tag:AIRequiresOp];
	[menu addItemWithTitle:AILocalizedString(@"Deop", nil) target:self action:@selector(deop) keyEquivalent:@"" tag:AIRequiresOp];
	[menu addItemWithTitle:AILocalizedString(@"Voice", nil) target:self action:@selector(voice) keyEquivalent:@"" tag:AIRequiresHalfop];
	[menu addItemWithTitle:AILocalizedString(@"Devoice", nil) target:self action:@selector(devoice) keyEquivalent:@"" tag:AIRequiresHalfop];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:AILocalizedString(@"Kick", nil) target:self action:@selector(kick) keyEquivalent:@"" tag:AIRequiresHalfop];
	[menu addItemWithTitle:AILocalizedString(@"Ban", nil) target:self action:@selector(ban) keyEquivalent:@"" tag:AIRequiresHalfop];
	[menu addItemWithTitle:AILocalizedString(@"Bankick", nil) target:self action:@selector(bankick) keyEquivalent:@"" tag:AIRequiresHalfop];
	return menu;
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem
{
	AIOperationRequirement requirement = (AIOperationRequirement)menuItem.tag;
	AIChat *chat = adium.interfaceController.activeChat;
	BOOL anySelected = chat.chatContainer.messageViewController.selectedListObjects.count > 0;
	AIGroupChatFlags flags = [self flagsInChat:chat];

	switch (requirement) {
		case AIRequiresHalfop:
			return anySelected && self.online && (flags & (AIGroupChatOp | AIGroupChatHalfOp));
		case AIRequiresOp:
			return anySelected && self.online && (flags & AIGroupChatOp);
		case AIRequiresNoLevel:
			return anySelected && self.online;
		default:
			return YES;
	}
}

- (NSArray<NSString *> *)selectedNicks
{
	AIChat *chat = adium.interfaceController.activeChat;
	NSMutableArray *nicks = [NSMutableArray array];
	for (AIListObject *object in chat.chatContainer.messageViewController.selectedListObjects) {
		[nicks addObject:object.formattedUID ?: object.UID];
	}
	return nicks;
}

- (NSString *)activeChannel
{
	AIChat *chat = adium.interfaceController.activeChat;
	return (chat.account == self && chat.isGroupChat) ? [self targetForChat:chat] : nil;
}

- (void)whoisSelected
{
	[self noteReplyChat:adium.interfaceController.activeChat];
	for (NSString *nick in [self selectedNicks]) [_session whois:nick];
}

- (void)op { [self applyMode:@"+o" toNicks:[self selectedNicks] inChannel:[self activeChannel]]; }
- (void)deop { [self applyMode:@"-o" toNicks:[self selectedNicks] inChannel:[self activeChannel]]; }
- (void)voice { [self applyMode:@"+v" toNicks:[self selectedNicks] inChannel:[self activeChannel]]; }
- (void)devoice { [self applyMode:@"-v" toNicks:[self selectedNicks] inChannel:[self activeChannel]]; }

- (void)kick
{
	NSString *channel = [self activeChannel];
	if (!channel) return;
	for (NSString *nick in [self selectedNicks]) [_session sendCommand:@"KICK" params:@[channel, nick]];
}

- (void)ban
{
	NSMutableArray *masks = [NSMutableArray array];
	for (NSString *nick in [self selectedNicks]) [masks addObject:[self banMaskForTarget:nick]];
	[self applyMode:@"+b" toNicks:masks inChannel:[self activeChannel]];
}

- (void)bankick
{
	[self ban];
	[self kick];
}

#pragma mark Account menu

- (NSArray *)accountActionMenuItems
{
	if (!self.online) return nil;
	NSMenuItem *list = [[NSMenuItem alloc] initWithTitle:[AILocalizedString(@"List Channels", nil) stringByAppendingEllipsis]
	                                              action:@selector(showChannelList:)
	                                       keyEquivalent:@""];
	list.target = self;
	return @[list];
}

- (void)showChannelList:(id)sender
{
	[[FDIRCChannelListWindowController controllerForAccount:self] showWindow:nil];
}

@end
