/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// An IRC account found in Adium's settings, with the settings Fadim takes over from it.
@interface FDAdiumImportAccount : NSObject
/// The account's name in Adium: its nickname, which Fadim keeps as the account's name too.
@property (nonatomic, readonly) NSString *UID;
/// The server, or nil when Adium had none saved.
@property (nonatomic, readonly, nullable) NSString *host;
/// Account preferences Fadim knows, as Adium saved them: server, port, TLS, user and real name,
/// encoding, quit message, CTCP answers and connect commands. Nothing else is read, and no password:
/// Adium kept those in the keychain, which the import leaves alone.
@property (nonatomic, readonly) NSDictionary<NSString *, id> *preferences;
/// Connect commands left out because they send a password ("/msg NickServ IDENTIFY ...").
@property (nonatomic, readonly) NSUInteger commandsLeftOut;
@end

/*!
 * What Fadim can import from an Adium profile, and the copying of it.
 *
 * Adium kept its settings in ~/Library/Application Support/Adium 2.0/Users/Default, laid out as
 * Fadim's own profile is. The import reads that folder and never writes to it: IRC accounts become new
 * Fadim accounts, and IRC transcripts are copied into Fadim's Logs folder. Accounts of other services,
 * contacts, passwords and every other setting stay behind.
 */
@interface FDAdiumImport : NSObject

/// The Adium profile in the current user's home folder.
+ (NSString *)defaultProfilePath;

/// Nil when the folder holds no Adium account list and no IRC transcripts.
- (nullable instancetype)initWithProfile:(NSString *)profilePath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) NSString *profilePath;
/// Adium's IRC accounts, in Adium's order.
@property (nonatomic, readonly) NSArray<FDAdiumImportAccount *> *accounts;
/// Adium's IRC transcripts: each a path under Adium's Logs folder ("IRC.nick/#chan/#chan (date).chatlog").
@property (nonatomic, readonly) NSArray<NSString *> *transcripts;

/*!
 * Copies every transcript into a Fadim Logs folder, file by file, as Fadim's own logs are kept:
 * folders readable by the user alone, files too. A file already there is never replaced, and a
 * symbolic link in Adium's folder is not followed. Each file appears whole or not at all, so a copy
 * cut short leaves nothing that a later import would take for a finished one. Safe to call off the
 * main thread.
 *
 * @param copied  set to the number of transcripts that gained at least one file
 * @param skipped set to the number of transcripts that were there already, whole
 * @return NO when a file could not be copied, after setting the counts so far; the error says which
 */
- (BOOL)copyTranscriptsTo:(NSString *)logsFolder copied:(NSUInteger *)copied skipped:(NSUInteger *)skipped
                    error:(NSError **)error;

@end

/// Whether a connect command, as typed in an account's settings, sends a password: an IDENTIFY or
/// the like to a network service, or PASS, OPER or AUTHENTICATE sent as they are.
FOUNDATION_EXPORT BOOL FDAdiumImportCommandSendsPassword(NSString *command);

NS_ASSUME_NONNULL_END
