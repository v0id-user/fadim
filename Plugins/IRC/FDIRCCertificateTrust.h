/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See the COPYING file included with this source distribution.
 */

#import <Cocoa/Cocoa.h>

@class FDIRCTrustFailure;

NS_ASSUME_NONNULL_BEGIN

/// Asks whether to trust a server certificate that macOS could not verify.
@interface FDIRCCertificateTrust : NSObject

/// Shows the warning once per certificate at a time. The completion runs on the main queue with YES
/// only when the user chose to trust this exact certificate.
+ (void)askToTrust:(FDIRCTrustFailure *)failure accountName:(NSString *)accountName completion:(void (^)(BOOL trust))completion;

/// "AB:CD:…" groups of a lower-case hex fingerprint, for display.
+ (NSString *)displayFingerprint:(NSString *)fingerprint;

@end

NS_ASSUME_NONNULL_END
