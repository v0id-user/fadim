/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/*!
 * @brief Delete chat logs whose last change is older than cutoff.
 *
 * Logs live in <logsFolder>/<service.account>/<chat>/, one "<name>.chatlog" folder per
 * conversation. A conversation is deleted when every file in it is older than cutoff, unless it
 * holds one of keepPaths (logs still being written). A chat folder left empty is removed too.
 *
 * @return The paths of the deleted log files, for removal from the search index.
 */
NSSet<NSString *> *FDDeleteLogsOlderThan(NSString *logsFolder, NSDate *cutoff, NSSet<NSString *> *keepPaths);

NS_ASSUME_NONNULL_END
