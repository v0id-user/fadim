/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The URL scheme the message view loads its page, style files, icons and emoticons from.
extern NSString * const FDMessageViewURLScheme;

/// The fadim-file URL for a file or folder on disk, as a string to put in HTML. Folders end in a slash.
NSString *FDMessageViewURLStringForPath(NSString *path);

/// The file a fadim-file URL names, or nil for any other URL.
NSString * _Nullable FDPathForMessageViewURL(NSURL *url);

/// Serves the message view's pages, and files from Fadim's own folders only: the app, its Application
/// Support folder and its caches, plus images in the temporary folder. Nothing else on disk can be read,
/// and every page carries a Content-Security-Policy that blocks network loads.
@interface FDMessageViewResources : NSObject <WKURLSchemeHandler>

+ (instancetype)sharedResources;

/// Keeps the HTML for one page load and returns the URL that loads it. The page is served once.
- (NSURL *)URLForPageWithHTML:(NSString *)html;

/// YES when the file may be shown in the message view.
- (BOOL)canServePath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
