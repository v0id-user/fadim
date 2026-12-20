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

#import <Adium/AIAccount.h>
#import <Adium/AIChat.h>

#define KEY_IRC_USE_SSL					@"IRC:Use SSL"
#define KEY_IRC_COMMANDS				@"IRC:Commands"
#define KEY_IRC_USERNAME				@"IRC:Username"
#define KEY_IRC_REALNAME				@"IRC:Realname"
#define KEY_IRC_ENCODING				@"IRC:Encoding"
/// NSNumber holding an FDIRCAuthenticationMode.
#define KEY_IRC_AUTHENTICATION			@"IRC:Authentication"
#define KEY_IRC_SASL_USERNAME			@"IRC:SASL Username"
/// SHA-256 fingerprint (lower-case hex) of the keychain certificate the account presents to the server.
#define KEY_IRC_CLIENT_CERTIFICATE		@"IRC:Client Certificate"
/// SHA-256 fingerprints (lower-case hex) of server certificates the user chose to trust.
#define KEY_IRC_TRUSTED_CERTIFICATES	@"IRC:Trusted Certificates"
#define KEY_IRC_QUIT_MESSAGE			@"IRC:Quit Message"
#define KEY_IRC_CTCP_VERSION			@"IRC:Answer CTCP VERSION"
#define KEY_IRC_CTCP_TIME				@"IRC:Answer CTCP TIME"
/// Contacts kept in the contact list: lower-case nick -> array of group names.
#define KEY_IRC_CONTACTS				@"IRC:Contacts"
/// Newest message time seen per conversation, so replayed history is not shown twice.
#define KEY_IRC_LAST_SEEN				@"IRC:Last Seen"
#define KEY_IRC_LAST_SEEN_IDS			@"IRC:Last Seen IDs"

typedef enum {
	AIUnspecifiedOperation = 0,
	AIRequiresNoLevel,
	AIRequiresOp,
	AIRequiresHalfop
} AIOperationRequirement;

@interface ESIRCAccount : AIAccount

@property (readonly, nonatomic) NSString *defaultUsername;
@property (readonly, nonatomic) NSString *defaultRealname;
/// The nick in use on the server now; it can differ from the account's nick after a collision.
@property (readonly, nonatomic) NSString *currentNick;

- (void)identifyForName:(NSString *)name password:(NSString *)inPassword;
- (AIGroupChatFlags)flagsInChat:(AIChat *)chat;
- (void)sendRawCommand:(NSString *)command;
/// Ask the server for its channel list; results go to the channel list window.
- (void)requestChannelList:(NSString *)filter;
/// Open the channel or private chat an irc:// link names and bring it to the front. A channel is joined
/// when the account is connected, or as soon as it connects. key may be nil.
- (void)openLinkTarget:(NSString *)target isNick:(BOOL)isNick key:(NSString *)key;

@end
