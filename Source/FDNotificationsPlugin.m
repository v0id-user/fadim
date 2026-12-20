/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDNotificationsPlugin.h"
#import <UserNotifications/UserNotifications.h>
#import <Adium/AIChat.h>
#import <Adium/AIContentMessage.h>
#import <Adium/AIListObject.h>
#import <Adium/AIStatus.h>
#import <Adium/AIChatControllerProtocol.h>
#import <Adium/AIInterfaceControllerProtocol.h>
#import <Adium/AIStatusControllerProtocol.h>
#import <AIUtilities/AIAttributedStringAdditions.h>
#import <AIUtilities/AIImageAdditions.h>

#define KEY_CHAT_ID @"FadimChatID"

@interface FDNotificationsPlugin () <UNUserNotificationCenterDelegate>
- (void)deliverRequest:(UNNotificationRequest *)request;
@end

@implementation FDNotificationsPlugin

- (void)installPlugin
{
	[adium.contactAlertsController registerActionID:NOTIFICATION_ALERT_IDENTIFIER withHandler:self];
	[UNUserNotificationCenter currentNotificationCenter].delegate = self;
}

- (void)uninstallPlugin
{
	if ([UNUserNotificationCenter currentNotificationCenter].delegate == self) {
		[UNUserNotificationCenter currentNotificationCenter].delegate = nil;
	}
}

#pragma mark AIActionHandler

- (NSString *)shortDescriptionForActionID:(NSString *)actionID
{
	return AILocalizedString(@"Display a notification", nil);
}

- (NSString *)longDescriptionForActionID:(NSString *)actionID withDetails:(NSDictionary *)details
{
	return AILocalizedString(@"Display a notification", nil);
}

- (NSImage *)imageForActionID:(NSString *)actionID
{
	return [NSImage imageNamed:@"events-notification" forClass:[self class]];
}

- (AIActionDetailsPane *)detailsPaneForActionID:(NSString *)actionID
{
	return nil;
}

- (BOOL)allowMultipleActionsWithID:(NSString *)actionID
{
	return NO;
}

// The test probe can simulate activation here without changing focus for other apps.
- (BOOL)applicationIsActive
{
	return NSApp.isActive;
}

- (BOOL)performActionID:(NSString *)actionID forListObject:(AIListObject *)listObject withDetails:(NSDictionary *)details triggeringEventID:(NSString *)eventID userInfo:(id)userInfo
{
	if (adium.statusController.activeStatusState.silencesGrowl) return NO;

	AIChat *chat = [userInfo isKindOfClass:[NSDictionary class]] ? [userInfo objectForKey:@"AIChat"] : nil;
	AIContentObject *content = [userInfo isKindOfClass:[NSDictionary class]] ? [userInfo objectForKey:@"AIContentObject"] : nil;
	// The user is already reading this chat.
	if (chat && [self applicationIsActive] && chat == adium.interfaceController.activeChat) return NO;

	UNMutableNotificationContent *notification = [[[UNMutableNotificationContent alloc] init] autorelease];
	if ([adium.contactAlertsController isMessageEvent:eventID] && [content isKindOfClass:[AIContentMessage class]]) {
		NSString *sender = content.source.displayName ?: listObject.displayName;
		notification.title = chat.isGroupChat ? [NSString stringWithFormat:AILocalizedString(@"%@ in %@", "Notification title: sender in channel"), sender, chat.displayName] : sender;
		notification.body = [[content.message attributedStringByConvertingAttachmentsToStrings] string] ?: @"";
	} else {
		notification.title = listObject.displayName ?: chat.displayName ?: @"Fadim";
		notification.body = [adium.contactAlertsController naturalLanguageDescriptionForEventID:eventID
		                                                                             listObject:listObject
		                                                                               userInfo:userInfo
		                                                                         includeSubject:NO] ?: @"";
	}
	if (chat.uniqueChatID) {
		notification.threadIdentifier = chat.uniqueChatID;
		notification.userInfo = [NSDictionary dictionaryWithObject:chat.uniqueChatID forKey:KEY_CHAT_ID];
	}

	[self deliverRequest:[UNNotificationRequest requestWithIdentifier:[[NSUUID UUID] UUIDString] content:notification trigger:nil]];
	return YES;
}

/// Asks for permission the first time, then shows the notification. The integration tests replace this method.
- (void)deliverRequest:(UNNotificationRequest *)request
{
	UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
	[center requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *error) {
		if (!granted) {
			AILog(@"Notifications not allowed: %@", error);
			return;
		}
		[center addNotificationRequest:request withCompletionHandler:^(NSError *addError) {
			if (addError) AILog(@"Could not show a notification: %@", addError);
		}];
	}];
}

#pragma mark UNUserNotificationCenterDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions options))completionHandler
{
	completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler
{
	NSString *chatID = [response.notification.request.content.userInfo objectForKey:KEY_CHAT_ID];
	dispatch_async(dispatch_get_main_queue(), ^{
		for (AIChat *chat in adium.chatController.openChats) {
			if ([chat.uniqueChatID isEqualToString:chatID]) {
				[NSApp activateIgnoringOtherApps:YES];
				[adium.interfaceController setActiveChat:chat];
				break;
			}
		}
		completionHandler();
	});
}

@end
