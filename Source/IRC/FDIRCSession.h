/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>
#import "FDIRCConnection.h"
#import "FDIRCMessage.h"

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const FDIRCSessionErrorDomain;

typedef NS_ENUM(NSInteger, FDIRCSessionErrorCode) {
	FDIRCSessionErrorAuthenticationFailed = 1,
	FDIRCSessionErrorSASLUnavailable,
	FDIRCSessionErrorRegistrationTimedOut,
	FDIRCSessionErrorPingTimedOut,
	FDIRCSessionErrorServerError,
	FDIRCSessionErrorBanned,
	/// The server requires TLS (sts) and the connection was plaintext; reconnect over TLS to the port in
	/// the error's FDIRCSessionSecurePortKey.
	FDIRCSessionErrorSecureConnectionRequired,
};

/// In a FDIRCSessionErrorSecureConnectionRequired error: the TLS port, an NSNumber.
extern NSString *const FDIRCSessionSecurePortKey;

typedef NS_ENUM(NSInteger, FDIRCAuthenticationMode) {
	/// SASL PLAIN when the server offers it, otherwise the password is sent with PASS.
	FDIRCAuthenticationAutomatic = 0,
	/// PASS only (server or bouncer password); SASL is never attempted.
	FDIRCAuthenticationServerPassword,
	/// SASL PLAIN, and the connection is dropped when the server does not offer it.
	FDIRCAuthenticationSASLPlain,
	/// SASL EXTERNAL with the TLS client certificate.
	FDIRCAuthenticationSASLExternal,
	FDIRCAuthenticationNone,
};

/// How the session answers CTCP queries. Answers reveal details about the user's machine, so only
/// PING and CLIENTINFO are answered unless the user turns more on.
typedef NS_OPTIONS(NSUInteger, FDIRCCTCPReplies) {
	FDIRCCTCPReplyPing = 1 << 0,
	FDIRCCTCPReplyVersion = 1 << 1,
	FDIRCCTCPReplyTime = 1 << 2,
	FDIRCCTCPReplyClientInfo = 1 << 3,
	FDIRCCTCPReplySource = 1 << 4,
};

@interface FDIRCSessionConfiguration : NSObject <NSCopying>
@property (nonatomic, copy) NSString *host;
@property (nonatomic) uint16_t port;
@property (nonatomic) BOOL useTLS;
@property (nonatomic, copy) NSSet<NSString *> *pinnedFingerprints;
@property (nonatomic, nullable) SecIdentityRef clientIdentity;
@property (nonatomic, copy) NSString *nickname;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *realname;
@property (nonatomic, copy, nullable) NSString *password;
@property (nonatomic) FDIRCAuthenticationMode authenticationMode;
/// The SASL account name; the nickname when empty.
@property (nonatomic, copy, nullable) NSString *saslUsername;
/// Encoding for sending, and the fallback for received text that is not valid UTF-8.
@property (nonatomic) NSStringEncoding encoding;
@property (nonatomic) FDIRCCTCPReplies ctcpReplies;
@property (nonatomic, copy) NSString *versionReply;
/// Lines per burst and the pause between lines after it, to stay under server flood limits.
@property (nonatomic) NSUInteger floodBurst;
@property (nonatomic) NSTimeInterval floodInterval;
@end

typedef NS_ENUM(NSInteger, FDIRCEventType) {
	FDIRCEventJoin,
	FDIRCEventPart,
	FDIRCEventKick,
	FDIRCEventQuit,
	FDIRCEventNick,
	FDIRCEventTopic,
	FDIRCEventNames,
	FDIRCEventMode,
	FDIRCEventMemberChanged,
	FDIRCEventAway,
	FDIRCEventInvite,
	FDIRCEventError,
	FDIRCEventNotice,
	FDIRCEventWhois,
	FDIRCEventChannelList,
	FDIRCEventCTCPReply,
	FDIRCEventReadMarker,
	FDIRCEventMonitor,
	FDIRCEventTyping,
	FDIRCEventInfo,
	FDIRCEventOwnNick,
	FDIRCEventDCCRefused,
};

@interface FDIRCEvent : NSObject
@property (nonatomic) FDIRCEventType type;
@property (nonatomic, copy, nullable) NSString *channel;
@property (nonatomic, copy, nullable) NSString *nick;
@property (nonatomic, copy, nullable) NSString *otherNick;
@property (nonatomic, copy, nullable) NSString *text;
@property (nonatomic, copy, nullable) NSDate *date;
@property (nonatomic, copy, nullable) NSArray<NSString *> *channels;
@property (nonatomic, copy, nullable) NSDictionary *info;
@property (nonatomic, copy, nullable) NSArray *entries;
@property (nonatomic, copy, nullable) NSString *numeric;
@property (nonatomic) BOOL isSelf;
@property (nonatomic) BOOL isInitial;
@property (nonatomic) BOOL isHistory;
@property (nonatomic) BOOL flag;
@end

@interface FDIRCChatMessage : NSObject
/// The conversation: a channel name, or the other person's nick for a private message.
@property (nonatomic, copy) NSString *conversation;
@property (nonatomic, copy) NSString *nick;
@property (nonatomic, copy, nullable) NSString *user;
@property (nonatomic, copy, nullable) NSString *host;
@property (nonatomic, copy, nullable) NSString *account;
/// The text with IRC formatting codes still in it.
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSDate *date;
@property (nonatomic, copy, nullable) NSString *msgid;
@property (nonatomic, copy, nullable) NSString *replyTo;
@property (nonatomic) BOOL isAction;
@property (nonatomic) BOOL isNotice;
/// Sent by this user: an echo, a message from another client on the same bouncer, or history.
@property (nonatomic) BOOL isOwn;
/// Replayed history (chathistory, bouncer playback): show and log it, but raise no alerts.
@property (nonatomic) BOOL isHistory;
@property (nonatomic) BOOL isChannel;
/// The message was addressed to a channel member status prefix (e.g. @#channel).
@property (nonatomic, copy, nullable) NSString *statusPrefix;
@end

@interface FDIRCMember : NSObject
@property (nonatomic, copy) NSString *nick;
@property (nonatomic, copy, nullable) NSString *user;
@property (nonatomic, copy, nullable) NSString *host;
@property (nonatomic, copy, nullable) NSString *account;
@property (nonatomic, copy, nullable) NSString *realname;
/// Channel status mode letters, highest first (e.g. @"ov").
@property (nonatomic, copy) NSString *modes;
@property (nonatomic) BOOL away;
@end

@interface FDIRCChannel : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *topic;
@property (nonatomic, copy, nullable) NSString *topicSetter;
@property (nonatomic, copy, nullable) NSDate *topicDate;
@property (nonatomic, copy, nullable) NSString *modes;
@property (nonatomic, copy, nullable) NSString *key;
/// Members by case-folded nick.
@property (nonatomic, readonly) NSMutableDictionary<NSString *, FDIRCMember *> *members;
@property (nonatomic) BOOL joined;
@end

@class FDIRCSession;

@protocol FDIRCSessionDelegate <NSObject>
- (void)sessionDidRegister:(FDIRCSession *)session;
/// Registration finished and the message of the day is over: join channels now.
- (void)sessionIsReady:(FDIRCSession *)session;
- (void)session:(FDIRCSession *)session didDisconnectWithError:(nullable NSError *)error;
- (void)session:(FDIRCSession *)session didReceiveMessage:(FDIRCChatMessage *)message;
- (void)session:(FDIRCSession *)session didReceiveEvent:(FDIRCEvent *)event;
@optional
/// The newest message time already shown for a conversation, so history before it is not shown twice.
- (nullable NSDate *)session:(FDIRCSession *)session lastSeenDateForConversation:(NSString *)conversation;
/// The msgids of every message shown at that newest time. Several messages can share a millisecond; with
/// these, history starts at that time and skips only them, so the others are not lost.
- (nullable NSSet<NSString *> *)session:(FDIRCSession *)session lastSeenMessageIDsForConversation:(NSString *)conversation;
/// Every line in and out, with passwords removed, for the debug log.
- (void)session:(FDIRCSession *)session logLine:(NSString *)line outgoing:(BOOL)outgoing;
/// A TLS connection's server said every connection to it must use TLS for this many seconds (0: no longer).
- (void)session:(FDIRCSession *)session requiresSecureConnectionsFor:(NSTimeInterval)duration;
/// The lines that arrived together, and every event they made, have all been handled.
- (void)sessionDidHandleReceivedLines:(FDIRCSession *)session;
@end

@interface FDIRCSession : NSObject <FDIRCConnectionDelegate>

- (instancetype)initWithConfiguration:(FDIRCSessionConfiguration *)configuration;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<FDIRCSessionDelegate> delegate;
@property (nonatomic, readonly) FDIRCSessionConfiguration *configuration;
@property (nonatomic, readonly, nullable) FDIRCConnection *connection;

@property (nonatomic, readonly) BOOL connected;
/// YES while lines that arrived together are being handled; sessionDidHandleReceivedLines: follows them.
@property (nonatomic, readonly) BOOL handlingReceivedLines;
/// What this TLS connection's server last said about requiring TLS (sts), in seconds; nil if nothing.
@property (nonatomic, readonly, nullable) NSNumber *secureConnectionDuration;
@property (nonatomic, readonly) BOOL registered;
@property (nonatomic, readonly) NSString *nickname;
@property (nonatomic, readonly, nullable) NSString *serverName;
@property (nonatomic, readonly, nullable) NSString *networkName;
/// Capabilities the server acknowledged.
@property (nonatomic, readonly) NSSet<NSString *> *enabledCapabilities;
/// ISUPPORT tokens from 005, upper-case keys.
@property (nonatomic, readonly) NSDictionary<NSString *, NSString *> *isupport;
@property (nonatomic, readonly) NSDictionary<NSString *, FDIRCChannel *> *channels;
@property (nonatomic, readonly, nullable) NSString *ownAccount;
@property (nonatomic, readonly, nullable) NSString *awayMessage;

- (void)connect;
/// Send QUIT and close.
- (void)disconnectWithMessage:(nullable NSString *)message;

- (BOOL)hasCapability:(NSString *)capability;
- (BOOL)isChannelName:(NSString *)name;
/// Case-fold a nick or channel name according to the server's CASEMAPPING.
- (NSString *)foldCase:(NSString *)name;
- (BOOL)name:(NSString *)a isEqualToName:(NSString *)b;
- (nullable FDIRCChannel *)channelNamed:(NSString *)name;
/// The channel status prefix characters and their modes, highest first (from PREFIX).
@property (nonatomic, readonly) NSString *prefixCharacters;
@property (nonatomic, readonly) NSString *prefixModes;

/// Queue a raw line (subject to flood control).
- (void)sendLine:(NSString *)line;
- (void)sendCommand:(NSString *)command params:(NSArray<NSString *> *)params;
- (void)sendCommand:(NSString *)command params:(NSArray<NSString *> *)params tags:(nullable NSDictionary<NSString *, NSString *> *)tags;

/// Send a message, split to fit the line length. Newlines become separate lines, or one multiline
/// batch when the server supports draft/multiline.
- (void)sendMessage:(NSString *)text to:(NSString *)target action:(BOOL)action notice:(BOOL)notice;
- (void)sendCTCP:(NSString *)command argument:(nullable NSString *)argument to:(NSString *)target;
- (void)joinChannel:(NSString *)channel key:(nullable NSString *)key;
- (void)partChannel:(NSString *)channel reason:(nullable NSString *)reason;
- (void)setTopic:(NSString *)topic forChannel:(NSString *)channel;
- (void)setAway:(nullable NSString *)message;
- (void)changeNick:(NSString *)nick;
- (void)whois:(NSString *)nick;
- (void)requestChannelList:(nullable NSString *)filter;
- (void)requestMOTD;
- (void)markRead:(NSString *)target date:(NSDate *)date;
- (void)sendTyping:(NSString *)state to:(NSString *)target;
- (void)monitorNicks:(NSArray<NSString *> *)nicks;
- (void)unmonitorNicks:(NSArray<NSString *> *)nicks;

/// Split text into pieces that fit one PRIVMSG to target. Exposed for tests.
- (NSArray<NSString *> *)splitText:(NSString *)text forCommand:(NSString *)command target:(NSString *)target;

/// Feed a line as if it came from the server. For tests.
- (void)handleLine:(NSString *)line;

@end

NS_ASSUME_NONNULL_END
