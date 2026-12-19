/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See License.txt included with this source distribution.
 */

#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

/// A certificate with its private key, from the user's keychains, that an account can present to the server:
/// for SASL EXTERNAL, or for services that recognize the certificate's fingerprint (CertFP).
///
/// An account keeps only the certificate's SHA-256 fingerprint, which is not a secret; the key stays in the
/// keychain, and macOS asks the user before Fadim may sign with it.
@interface FDIRCClientCertificate : NSObject

@property (nonatomic, readonly) SecIdentityRef identity;
/// Lower-case hex SHA-256 of the certificate.
@property (nonatomic, readonly, copy) NSString *fingerprint;
/// The certificate's summary (usually its common name).
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, nullable) NSDate *expiry;

/// Every identity in the keychains macOS searches, sorted by name.
+ (NSArray<FDIRCClientCertificate *> *)availableCertificates;

/// The identity with this fingerprint, or nil when it is no longer in any keychain.
+ (nullable FDIRCClientCertificate *)certificateWithFingerprint:(NSString *)fingerprint;

- (nullable instancetype)initWithIdentity:(SecIdentityRef)identity;

@end

NS_ASSUME_NONNULL_END
