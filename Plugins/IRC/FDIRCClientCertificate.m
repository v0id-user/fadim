/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See License.txt included with this source distribution.
 */

#import "FDIRCClientCertificate.h"
#import "FDIRCConnection.h"

@implementation FDIRCClientCertificate {
	SecIdentityRef _identity;
}

+ (NSArray<FDIRCClientCertificate *> *)availableCertificates
{
	// Only references come back: listing identities reads no private key, so macOS asks nothing here.
	CFTypeRef result = NULL;
	OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)@{(id)kSecClass: (id)kSecClassIdentity,
	                                                                  (id)kSecMatchLimit: (id)kSecMatchLimitAll,
	                                                                  (id)kSecReturnRef: @YES}, &result);
	NSArray *identities = (status == errSecSuccess) ? CFBridgingRelease(result) : @[];
	NSMutableArray<FDIRCClientCertificate *> *certificates = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	for (id identity in identities) {
		if (CFGetTypeID((__bridge CFTypeRef)identity) != SecIdentityGetTypeID()) continue;
		FDIRCClientCertificate *certificate = [[FDIRCClientCertificate alloc] initWithIdentity:(__bridge SecIdentityRef)identity];
		// The same identity can be in more than one keychain.
		if (!certificate || [seen containsObject:certificate.fingerprint]) continue;
		[seen addObject:certificate.fingerprint];
		[certificates addObject:certificate];
	}
	[certificates sortUsingComparator:^NSComparisonResult(FDIRCClientCertificate *a, FDIRCClientCertificate *b) {
		return [a.name localizedStandardCompare:b.name];
	}];
	return certificates;
}

+ (nullable FDIRCClientCertificate *)certificateWithFingerprint:(NSString *)fingerprint
{
	for (FDIRCClientCertificate *certificate in [self availableCertificates]) {
		if ([certificate.fingerprint isEqualToString:fingerprint.lowercaseString]) return certificate;
	}
	return nil;
}

- (nullable instancetype)initWithIdentity:(SecIdentityRef)identity
{
	SecCertificateRef certificate = NULL;
	if (!identity || SecIdentityCopyCertificate(identity, &certificate) != errSecSuccess || !certificate) return nil;
	if ((self = [super init])) {
		_identity = (SecIdentityRef)CFRetain(identity);
		_fingerprint = [FDIRCConnection fingerprintForCertificate:certificate];
		_name = CFBridgingRelease(SecCertificateCopySubjectSummary(certificate)) ?: _fingerprint;
		NSDictionary *values = CFBridgingRelease(SecCertificateCopyValues(certificate, (__bridge CFArrayRef)@[(id)kSecOIDX509V1ValidityNotAfter], NULL));
		NSNumber *notAfter = values[(id)kSecOIDX509V1ValidityNotAfter][(id)kSecPropertyKeyValue];
		if ([notAfter isKindOfClass:[NSNumber class]]) _expiry = [NSDate dateWithTimeIntervalSinceReferenceDate:notAfter.doubleValue];
	}
	CFRelease(certificate);
	return self;
}

- (void)dealloc
{
	if (_identity) CFRelease(_identity);
}

- (SecIdentityRef)identity
{
	return _identity;
}

@end
