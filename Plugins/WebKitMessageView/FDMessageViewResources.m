/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDMessageViewResources.h"
#import <Adium/AIAdiumProtocol.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString * const FDMessageViewURLScheme = @"fadim-file";

static NSString * const FDMessageViewURLPrefix = @"fadim-file://local";
static NSString * const FDPageFolder = @"/.fadim-page/";

// Message styles are HTML, CSS and JavaScript written for Adium, so inline scripts and styles stay
// allowed. Everything they load must come from this scheme: no network, no plugins, no frames.
static NSString * const FDPagePolicy =
	@"default-src 'none'; "
	@"script-src fadim-file: 'unsafe-inline' 'unsafe-eval'; "
	@"style-src fadim-file: 'unsafe-inline'; "
	@"img-src fadim-file: data:; "
	@"font-src fadim-file: data:; "
	@"media-src fadim-file:; "
	@"base-uri fadim-file:; "
	@"form-action 'none'";

NSString *FDMessageViewURLStringForPath(NSString *path)
{
	// A file URL already percent-encodes the path and marks folders with a trailing slash.
	NSString *fileURL = [NSURL fileURLWithPath:path].absoluteString;
	return [FDMessageViewURLPrefix stringByAppendingString:[fileURL substringFromIndex:@"file://".length]];
}

NSString *FDPathForMessageViewURL(NSURL *url)
{
	if ([url.scheme caseInsensitiveCompare:FDMessageViewURLScheme] != NSOrderedSame) return nil;
	if (![url.host isEqualToString:@"local"]) return nil;
	NSString *path = url.path;
	return path.length ? path : nil;
}

@implementation FDMessageViewResources {
	NSMutableDictionary<NSString *, NSString *> *_pages;
	NSArray<NSString *> *_roots;
	NSString *_imageRoot;
}

+ (instancetype)sharedResources
{
	static FDMessageViewResources *shared;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ shared = [[FDMessageViewResources alloc] init]; });
	return shared;
}

- (instancetype)init
{
	if ((self = [super init])) {
		_pages = [NSMutableDictionary dictionary];
	}
	return self;
}

- (NSURL *)URLForPageWithHTML:(NSString *)html
{
	NSString *name = [[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"html"];
	_pages[name] = html;
	return [NSURL URLWithString:[NSString stringWithFormat:@"%@%@%@", FDMessageViewURLPrefix, FDPageFolder, name]];
}

/// The folders files may come from, resolved, so a path cannot step out of them through a link.
- (NSArray<NSString *> *)roots
{
	if (!_roots) {
		NSMutableArray *roots = [NSMutableArray array];
		for (NSString *folder in @[NSBundle.mainBundle.bundlePath, adium.applicationSupportDirectory ?: @"", adium.cachesPath ?: @""]) {
			if (folder.length) [roots addObject:folder.stringByResolvingSymlinksInPath];
		}
		_roots = roots;
		_imageRoot = NSTemporaryDirectory().stringByResolvingSymlinksInPath;
	}
	return _roots;
}

static BOOL FDPathIsInside(NSString *path, NSString *folder)
{
	if (!folder.length) return NO;
	NSString *prefix = [folder hasSuffix:@"/"] ? folder : [folder stringByAppendingString:@"/"];
	return [path hasPrefix:prefix];
}

- (BOOL)canServePath:(NSString *)path
{
	NSString *resolved = path.stringByStandardizingPath.stringByResolvingSymlinksInPath;
	for (NSString *root in [self roots]) {
		if (FDPathIsInside(resolved, root)) return YES;
	}
	// The HTML encoder writes pasted and received images to the temporary folder, which other apps share.
	UTType *type = [UTType typeWithFilenameExtension:resolved.pathExtension];
	return FDPathIsInside(resolved, _imageRoot) && [type conformsToType:UTTypeImage];
}

#pragma mark WKURLSchemeHandler

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task
{
	NSURL *url = task.request.URL;
	NSString *path = FDPathForMessageViewURL(url);

	if ([path hasPrefix:FDPageFolder]) {
		NSString *name = path.lastPathComponent;
		NSString *html = _pages[name];
		[_pages removeObjectForKey:name];
		if (!html) {
			[self finishTask:task status:404 type:@"text/plain" data:[NSData data] headers:nil];
			return;
		}
		[self finishTask:task status:200 type:@"text/html; charset=utf-8" data:[html dataUsingEncoding:NSUTF8StringEncoding]
		         headers:@{@"Content-Security-Policy": FDPagePolicy}];
		return;
	}

	if (!path || ![self canServePath:path]) {
		NSLog(@"Message view: refused %@", url);
		[self finishTask:task status:403 type:@"text/plain" data:[NSData data] headers:nil];
		return;
	}

	NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
	if (!data) {
		[self finishTask:task status:404 type:@"text/plain" data:[NSData data] headers:nil];
		return;
	}
	NSString *type = [UTType typeWithFilenameExtension:path.pathExtension].preferredMIMEType ?: @"application/octet-stream";
	if ([type hasPrefix:@"text/"]) type = [type stringByAppendingString:@"; charset=utf-8"];
	[self finishTask:task status:200 type:type data:data headers:nil];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task
{
	// Every task finishes before startURLSchemeTask: returns; there is nothing to stop.
}

- (void)finishTask:(id<WKURLSchemeTask>)task status:(NSInteger)status type:(NSString *)type data:(NSData *)data
           headers:(NSDictionary<NSString *, NSString *> *)headers
{
	NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:headers ?: @{}];
	fields[@"Content-Type"] = type;
	fields[@"Content-Length"] = [NSString stringWithFormat:@"%lu", (unsigned long)data.length];
	NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:task.request.URL statusCode:status
	                                                         HTTPVersion:@"HTTP/1.1" headerFields:fields];
	[task didReceiveResponse:response];
	[task didReceiveData:data];
	[task didFinish];
}

@end
