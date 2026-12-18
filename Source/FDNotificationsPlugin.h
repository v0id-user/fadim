/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import <Adium/AIPlugin.h>
#import <Adium/AIContactAlertsControllerProtocol.h>

#define NOTIFICATION_ALERT_IDENTIFIER @"Notification"

/*!
 * @class FDNotificationsPlugin
 * @brief The "Display a notification" event action, shown through macOS Notification Center.
 *
 * Clicking a notification brings the chat it came from to the front. Nothing is shown while the
 * active status silences notifications, and permission is asked for only when the first one is due.
 */
@interface FDNotificationsPlugin : AIPlugin <AIActionHandler>
@end
