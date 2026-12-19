/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDIRCSTS.h"

static NSString *const FDSTSPoliciesKey = @"FDIRCSTSPolicies";
static NSString *const FDSTSPortKey = @"port";
static NSString *const FDSTSExpiresKey = @"expires";

@implementation FDIRCSTSAdvertisement

+ (nullable instancetype)advertisementWithValue:(nullable NSString *)value secure:(BOOL)secure
{
	if (!value.length) return nil;
	NSInteger port = -1;
	long long duration = -1;
	for (NSString *pair in [value componentsSeparatedByString:@","]) {
		NSRange equals = [pair rangeOfString:@"="];
		NSString *key = equals.location == NSNotFound ? pair : [pair substringToIndex:equals.location];
		NSString *text = equals.location == NSNotFound ? @"" : [pair substringFromIndex:NSMaxRange(equals)];
		NSScanner *scanner = [NSScanner scannerWithString:text];
		long long number = 0;
		BOOL whole = text.length && [scanner scanLongLong:&number] && scanner.isAtEnd && number >= 0;
		// Keys the client does not know, and "preload", are ignored.
		if ([key isEqualToString:@"port"]) port = whole && number > 0 && number <= UINT16_MAX ? (NSInteger)number : -2;
		else if ([key isEqualToString:@"duration"]) duration = whole ? number : -2;
	}
	if (secure ? duration < 0 : port < 0) return nil;
	FDIRCSTSAdvertisement *advertisement = [[self alloc] init];
	if (advertisement) {
		advertisement->_port = port > 0 ? (uint16_t)port : 0;
		advertisement->_duration = duration > 0 ? (NSTimeInterval)duration : 0;
	}
	return advertisement;
}

@end

@implementation FDIRCSTSPolicyStore {
	NSMutableDictionary<NSString *, NSDictionary *> *_policies;
	void (^_save)(NSDictionary *);
}

+ (instancetype)sharedStore
{
	static FDIRCSTSPolicyStore *store;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSDictionary *saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:FDSTSPoliciesKey];
		store = [[self alloc] initWithPolicies:saved save:^(NSDictionary *policies) {
			[[NSUserDefaults standardUserDefaults] setObject:policies forKey:FDSTSPoliciesKey];
		}];
	});
	return store;
}

- (instancetype)initWithPolicies:(nullable NSDictionary *)policies save:(nullable void (^)(NSDictionary *))save
{
	if ((self = [super init])) {
		_policies = [NSMutableDictionary dictionary];
		[policies enumerateKeysAndObjectsUsingBlock:^(id host, id policy, BOOL *stop) {
			if ([host isKindOfClass:[NSString class]] && [policy isKindOfClass:[NSDictionary class]] &&
			    [policy[FDSTSPortKey] isKindOfClass:[NSNumber class]] && [policy[FDSTSExpiresKey] isKindOfClass:[NSDate class]])
				self->_policies[host] = policy;
		}];
		_save = [save copy];
	}
	return self;
}

- (uint16_t)securePortForHost:(NSString *)host
{
	NSString *key = host.lowercaseString;
	NSDictionary *policy = _policies[key];
	if (!policy) return 0;
	if ([policy[FDSTSExpiresKey] timeIntervalSinceNow] <= 0) {
		[_policies removeObjectForKey:key];
		if (_save) _save([_policies copy]);
		return 0;
	}
	NSInteger port = [policy[FDSTSPortKey] integerValue];
	return port > 0 && port <= UINT16_MAX ? (uint16_t)port : 0;
}

- (void)setPolicyForHost:(NSString *)host port:(uint16_t)port duration:(NSTimeInterval)duration
{
	if (!host.length) return;
	NSString *key = host.lowercaseString;
	if (duration <= 0 || port == 0) [_policies removeObjectForKey:key];
	else _policies[key] = @{FDSTSPortKey: @(port), FDSTSExpiresKey: [NSDate dateWithTimeIntervalSinceNow:duration]};
	if (_save) _save([_policies copy]);
}

@end
