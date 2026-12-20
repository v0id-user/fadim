/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const FDIRCConnectionErrorDomain;

typedef NS_ENUM(NSInteger, FDIRCConnectionErrorCode) {
	FDIRCConnectionErrorTimedOut = 1,
	FDIRCConnectionErrorUntrustedCertificate,
	FDIRCConnectionErrorLineTooLong,
	FDIRCConnectionErrorNetworkLost,
	FDIRCConnectionErrorClosedByServer,
};

/// What was wrong with a server certificate the system did not trust.
@interface FDIRCTrustFailure : NSObject
@property (nonatomic, copy) NSString *host;
@property (nonatomic, copy) NSString *reason;
/// SHA-256 of the leaf certificate, lowercase hex without separators.
@property (nonatomic, copy) NSString *fingerprint;
/// The certificate chain the server presented, leaf first, as SecCertificateRef objects.
@property (nonatomic, copy) NSArray *certificates;
@end

@class FDIRCConnection;

@protocol FDIRCConnectionDelegate <NSObject>
- (void)connectionDidOpen:(FDIRCConnection *)connection;
/// One line without its line ending, as raw bytes; the session decodes the text.
- (void)connection:(FDIRCConnection *)connection didReceiveLine:(NSData *)line;
- (void)connection:(FDIRCConnection *)connection didCloseWithError:(nullable NSError *)error;
@optional
/// After the lines that arrived together have all gone to connection:didReceiveLine:.
- (void)connectionDidReceiveLines:(FDIRCConnection *)connection;
@end

/*!
 * A line-based TCP connection, with TLS when asked, built on Network.framework.
 *
 * TLS uses the system trust store and checks the server name. A certificate that fails evaluation is
 * refused unless its SHA-256 fingerprint is in pinnedFingerprints, which only ever holds certificates the
 * user accepted after seeing them. TLS 1.2 is the minimum version.
 */
@interface FDIRCConnection : NSObject

- (instancetype)initWithHost:(NSString *)host
                        port:(uint16_t)port
                      useTLS:(BOOL)useTLS
          pinnedFingerprints:(NSSet<NSString *> *)pinnedFingerprints
                       queue:(dispatch_queue_t)queue NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<FDIRCConnectionDelegate> delegate;
@property (nonatomic, readonly) NSString *host;
@property (nonatomic, readonly) uint16_t port;
@property (nonatomic, readonly) BOOL useTLS;
/// A client certificate identity for TLS client authentication (SASL EXTERNAL, CertFP).
@property (nonatomic, nullable) SecIdentityRef clientIdentity;
/// Seconds to wait for the connection to become ready.
@property (nonatomic) NSTimeInterval connectTimeout;

/// Set once a certificate was refused; read it in didCloseWithError.
@property (nonatomic, readonly, nullable) FDIRCTrustFailure *trustFailure;
/// The negotiated TLS version and cipher suite, once open.
@property (nonatomic, readonly, nullable) NSString *tlsDescription;
/// YES when the connection is open over TLS with a certificate the system trusted (not a pinned exception).
@property (nonatomic, readonly) BOOL systemTrusted;

- (void)open;
- (void)close;
/// Send one line; CR LF is appended.
- (void)sendLineData:(NSData *)line;

+ (NSString *)fingerprintForCertificate:(SecCertificateRef)certificate;

@end

NS_ASSUME_NONNULL_END
