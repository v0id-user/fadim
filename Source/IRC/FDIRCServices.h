/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// What stands in for a password wherever Fadim shows or keeps text: always the same length, so it says
/// nothing about the password.
FOUNDATION_EXPORT NSString *const FDIRCHiddenSecret;

/*!
 * The text of a message to a network service with its passwords hidden, or nil when it carries none.
 *
 * People identify to services by messaging them: "IDENTIFY <password>" to NickServ (or NS, Q, X,
 * AuthServ), "GHOST <nick> <password>", "SET PASSWORD <password>" and the like. Fadim sends such a
 * message as typed, and shows, logs and indexes it with each password replaced by FDIRCHiddenSecret.
 * The command word and any nick or channel before the password stay, so the user can still see what
 * was sent. A message to anyone else is never changed.
 */
FOUNDATION_EXPORT NSString *_Nullable FDIRCServicesTextHidingSecrets(NSString *target, NSString *text);

/*!
 * A protocol line, as written to or read from the server, with its passwords hidden, for the debug log:
 * PASS, AUTHENTICATE and OPER, messages to services, and services aliases sent as commands
 * ("NS IDENTIFY <password>"). Tags and the source prefix are kept as they are.
 */
FOUNDATION_EXPORT NSString *FDIRCLineHidingSecrets(NSString *line);

NS_ASSUME_NONNULL_END
