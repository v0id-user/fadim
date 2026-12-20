/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/*!
 * A server's Strict Transport Security advertisement: the value of its "sts" capability (IRCv3 sts).
 *
 * On a plaintext connection it names the port to reconnect to over TLS; on a TLS connection it says
 * how long every later connection to the host must use TLS. An advertisement missing the part its
 * connection needs counts as none.
 */
@interface FDIRCSTSAdvertisement : NSObject
/// Nil when the value holds no valid policy for a connection of this kind.
+ (nullable instancetype)advertisementWithValue:(nullable NSString *)value secure:(BOOL)secure;
/// On a plaintext connection: the TLS port to reconnect to.
@property (nonatomic, readonly) uint16_t port;
/// On a TLS connection: seconds the policy lasts from now; 0 ends it.
@property (nonatomic, readonly) NSTimeInterval duration;
@end

/*!
 * The hosts that must be reached over TLS, with the port to use and when that ends. Kept in the
 * preferences of the app, so every account that names the host follows it.
 */
@interface FDIRCSTSPolicyStore : NSObject
+ (instancetype)sharedStore;
/// A store over the given policies that hands every change to save; for tests.
- (instancetype)initWithPolicies:(nullable NSDictionary *)policies save:(nullable void (^)(NSDictionary *policies))save;
/// The TLS port every connection to the host must use, or 0 when no policy is in force.
- (uint16_t)securePortForHost:(NSString *)host;
/// Records a policy the host advertised over TLS on port, lasting duration seconds from now. A duration
/// of 0 removes the host's policy.
- (void)setPolicyForHost:(NSString *)host port:(uint16_t)port duration:(NSTimeInterval)duration;
@end

NS_ASSUME_NONNULL_END
