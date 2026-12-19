/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDIRCConnection.h"
#import <Network/Network.h>
#import <CommonCrypto/CommonDigest.h>
#import <stdatomic.h>
#import <os/lock.h>

NSErrorDomain const FDIRCConnectionErrorDomain = @"FDIRCConnectionErrorDomain";

// The IRCv3 limit for a line with tags is 8191 bytes of tags plus 512 for the rest. Anything far longer
// is not IRC; refusing it bounds how much a hostile server can make us buffer.
static const NSUInteger FDMaximumLineLength = 16384;
// How long the network may stay unusable before the connection is given up for a new one.
static const NSTimeInterval FDViabilityGrace = 20.0;
// Received bytes waiting for the delegate's queue. Reading pauses above this and resumes below half
// of it, so a server cannot make us hold more than about this much, while a slow interface never
// stops the socket from being drained for long enough for the server to drop us.
static const NSUInteger FDMaximumUnreadBytes = 4 * 1024 * 1024;

@implementation FDIRCTrustFailure
@end

@interface FDIRCConnection ()
@property (nonatomic, readwrite, nullable) FDIRCTrustFailure *trustFailure;
@property (nonatomic, readwrite, nullable) NSString *tlsDescription;
@property (nonatomic, readwrite) BOOL systemTrusted;
@end

@implementation FDIRCConnection {
	dispatch_queue_t _queue;
	dispatch_queue_t _networkQueue;
	dispatch_queue_t _verifyQueue;
	_Atomic(NSUInteger) _unreadBytes;
	BOOL _receivePaused; // only touched on _networkQueue
	// Bytes read and not yet taken on _queue. One block there takes all that came in before it ran, so lines
	// that arrive while the app is busy are handled together.
	os_unfair_lock _arrivedLock;
	NSMutableData *_arrived;
	BOOL _takeScheduled;
	nw_connection_t _connection;
	NSMutableData *_buffer;
	NSSet<NSString *> *_pinnedFingerprints;
	dispatch_source_t _connectTimer;
	dispatch_source_t _viabilityTimer;
	BOOL _ready;
	BOOL _closed;
	SecIdentityRef _clientIdentity;
}

- (instancetype)initWithHost:(NSString *)host
                        port:(uint16_t)port
                      useTLS:(BOOL)useTLS
          pinnedFingerprints:(NSSet<NSString *> *)pinnedFingerprints
                       queue:(dispatch_queue_t)queue
{
	if ((self = [super init])) {
		_host = [host copy];
		_port = port;
		_useTLS = useTLS;
		_pinnedFingerprints = [pinnedFingerprints copy];
		_queue = queue;
		_arrivedLock = OS_UNFAIR_LOCK_INIT;
		_arrived = [NSMutableData data];
		// Reading is what the user waits for: keep it ahead of busy drawing and background work.
		dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
		_networkQueue = dispatch_queue_create("io.github.v0id-user.fadim.irc-network", attributes);
		_verifyQueue = dispatch_queue_create("io.github.v0id-user.fadim.tls-verify", DISPATCH_QUEUE_SERIAL);
		_buffer = [NSMutableData data];
		_connectTimeout = 30.0;
	}
	return self;
}

- (void)dealloc
{
	if (_clientIdentity) CFRelease(_clientIdentity);
	if (_connectTimer) dispatch_source_cancel(_connectTimer);
	if (_viabilityTimer) dispatch_source_cancel(_viabilityTimer);
	if (_connection) nw_connection_cancel(_connection);
}

- (nullable SecIdentityRef)clientIdentity
{
	return _clientIdentity;
}

- (void)setClientIdentity:(nullable SecIdentityRef)clientIdentity
{
	if (clientIdentity) CFRetain(clientIdentity);
	if (_clientIdentity) CFRelease(_clientIdentity);
	_clientIdentity = clientIdentity;
}

+ (NSString *)fingerprintForCertificate:(SecCertificateRef)certificate
{
	NSData *der = CFBridgingRelease(SecCertificateCopyData(certificate));
	unsigned char digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(der.bytes, (CC_LONG)der.length, digest);
	NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
	for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
	return hex;
}

- (nw_parameters_t)parameters
{
	__weak FDIRCConnection *weakSelf = self;
	nw_parameters_configure_protocol_block_t configureTLS = NW_PARAMETERS_DISABLE_PROTOCOL;
	if (self.useTLS) {
		NSString *host = self.host;
		NSSet *pinned = _pinnedFingerprints;
		dispatch_queue_t verifyQueue = _verifyQueue;
		dispatch_queue_t queue = _queue;
		SecIdentityRef identity = _clientIdentity;
		configureTLS = ^(nw_protocol_options_t options) {
			sec_protocol_options_t security = nw_tls_copy_sec_protocol_options(options);
			sec_protocol_options_set_min_tls_protocol_version(security, tls_protocol_version_TLSv12);
			sec_protocol_options_set_tls_server_name(security, host.UTF8String);
			if (identity) {
				sec_identity_t secIdentity = sec_identity_create(identity);
				if (secIdentity) sec_protocol_options_set_local_identity(security, secIdentity);
			}
			sec_protocol_options_set_verify_block(security, ^(sec_protocol_metadata_t metadata, sec_trust_t trustRef, sec_protocol_verify_complete_t complete) {
				SecTrustRef trust = sec_trust_copy_ref(trustRef);
				SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)host);
				SecTrustSetPolicies(trust, policy);
				CFRelease(policy);

				CFErrorRef error = NULL;
				BOOL trusted = SecTrustEvaluateWithError(trust, &error);
				NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
				NSString *fingerprint = chain.count ? [FDIRCConnection fingerprintForCertificate:(__bridge SecCertificateRef)chain[0]] : @"";

				BOOL accept = trusted || (fingerprint.length && [pinned containsObject:fingerprint]);
				if (!trusted) {
					FDIRCTrustFailure *failure = [[FDIRCTrustFailure alloc] init];
					failure.host = host;
					failure.reason = error ? [(__bridge NSError *)error localizedDescription] : @"The certificate was not trusted.";
					failure.fingerprint = fingerprint;
					failure.certificates = chain ?: @[];
					dispatch_async(queue, ^{
						FDIRCConnection *strongSelf = weakSelf;
						// A pinned certificate is not a failure; keep the details only for refusals.
						if (!accept) strongSelf.trustFailure = failure;
					});
				}
				dispatch_async(queue, ^{ weakSelf.systemTrusted = trusted; });
				if (error) CFRelease(error);
				CFRelease(trust);
				complete(accept);
			}, verifyQueue);
		};
	}
	nw_parameters_t parameters = nw_parameters_create_secure_tcp(configureTLS, ^(nw_protocol_options_t options) {
		nw_tcp_options_set_enable_keepalive(options, true);
		nw_tcp_options_set_keepalive_idle_time(options, 60);
		nw_tcp_options_set_keepalive_interval(options, 15);
		nw_tcp_options_set_keepalive_count(options, 4);
		nw_tcp_options_set_no_delay(options, true);
	});
	return parameters;
}

- (void)open
{
	NSAssert(!_connection, @"open called twice");
	nw_endpoint_t endpoint = nw_endpoint_create_host(self.host.UTF8String, [NSString stringWithFormat:@"%u", self.port].UTF8String);
	_connection = nw_connection_create(endpoint, [self parameters]);
	// The connection lives on its own queue, so reading never waits for the delegate's queue (the main
	// thread, busy drawing a burst of messages). Everything the delegate sees is handed to _queue, in order.
	nw_connection_set_queue(_connection, _networkQueue);

	__weak FDIRCConnection *weakSelf = self;
	dispatch_queue_t queue = _queue;
	nw_connection_set_state_changed_handler(_connection, ^(nw_connection_state_t state, nw_error_t error) {
		dispatch_async(queue, ^{ [weakSelf connectionStateChanged:state error:error]; });
	});
	nw_connection_set_viability_changed_handler(_connection, ^(bool viable) {
		dispatch_async(queue, ^{ [weakSelf viabilityChanged:viable]; });
	});

	_connectTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
	dispatch_source_set_timer(_connectTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.connectTimeout * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
	dispatch_source_set_event_handler(_connectTimer, ^{
		FDIRCConnection *strongSelf = weakSelf;
		if (strongSelf && !strongSelf->_ready) {
			[strongSelf failWithError:[NSError errorWithDomain:FDIRCConnectionErrorDomain
			                                              code:FDIRCConnectionErrorTimedOut
			                                          userInfo:@{NSLocalizedDescriptionKey: @"The connection timed out."}]];
		}
	});
	dispatch_resume(_connectTimer);

	nw_connection_start(_connection);
}

- (void)close
{
	if (_closed) return;
	_closed = YES;
	[self cancelTimers];
	if (_connection) nw_connection_cancel(_connection);
}

- (void)cancelTimers
{
	if (_connectTimer) { dispatch_source_cancel(_connectTimer); _connectTimer = nil; }
	if (_viabilityTimer) { dispatch_source_cancel(_viabilityTimer); _viabilityTimer = nil; }
}

- (void)failWithError:(NSError *)error
{
	if (_closed) return;
	_closed = YES;
	[self cancelTimers];
	if (_connection) nw_connection_cancel(_connection);
	[self.delegate connection:self didCloseWithError:error];
}

- (NSError *)errorFromNetworkError:(nw_error_t)error
{
	if (self.trustFailure) {
		return [NSError errorWithDomain:FDIRCConnectionErrorDomain
		                           code:FDIRCConnectionErrorUntrustedCertificate
		                       userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"The certificate for %@ is not trusted: %@", self.host, self.trustFailure.reason]}];
	}
	if (!error) {
		return [NSError errorWithDomain:FDIRCConnectionErrorDomain
		                           code:FDIRCConnectionErrorClosedByServer
		                       userInfo:@{NSLocalizedDescriptionKey: @"The server closed the connection."}];
	}
	CFErrorRef cfError = nw_error_copy_cf_error(error);
	NSError *nsError = CFBridgingRelease(cfError);
	return nsError ?: [NSError errorWithDomain:FDIRCConnectionErrorDomain code:FDIRCConnectionErrorClosedByServer userInfo:nil];
}

- (void)connectionStateChanged:(nw_connection_state_t)state error:(nw_error_t)error
{
	switch (state) {
		case nw_connection_state_ready: {
			if (_closed) return;
			_ready = YES;
			if (_connectTimer) { dispatch_source_cancel(_connectTimer); _connectTimer = nil; }
			[self readTLSMetadata];
			[self.delegate connectionDidOpen:self];
			[self receive];
			break;
		}
		case nw_connection_state_waiting:
			// A refused certificate also lands here, and retrying cannot change the answer: report it now.
			// Anything else means no usable route yet; Network.framework retries until the connect timer fires.
			if (self.trustFailure || (error && nw_error_get_error_domain(error) == nw_error_domain_tls)) {
				[self failWithError:[self errorFromNetworkError:error]];
			}
			break;
		case nw_connection_state_failed:
			[self failWithError:[self errorFromNetworkError:error]];
			break;
		case nw_connection_state_cancelled:
			if (!_closed) {
				_closed = YES;
				[self cancelTimers];
				[self.delegate connection:self didCloseWithError:nil];
			}
			break;
		default:
			break;
	}
}

- (void)readTLSMetadata
{
	if (!self.useTLS) return;
	nw_protocol_metadata_t metadata = nw_connection_copy_protocol_metadata(_connection, nw_protocol_copy_tls_definition());
	if (!metadata) return;
	sec_protocol_metadata_t security = nw_tls_copy_sec_protocol_metadata(metadata);
	tls_protocol_version_t version = sec_protocol_metadata_get_negotiated_tls_protocol_version(security);
	tls_ciphersuite_t suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(security);
	NSString *versionName = (version == tls_protocol_version_TLSv13) ? @"TLS 1.3" : (version == tls_protocol_version_TLSv12) ? @"TLS 1.2" : @"TLS";
	self.tlsDescription = [NSString stringWithFormat:@"%@ (cipher suite 0x%04x)", versionName, (unsigned)suite];
}

- (void)viabilityChanged:(BOOL)viable
{
	if (viable) {
		if (_viabilityTimer) { dispatch_source_cancel(_viabilityTimer); _viabilityTimer = nil; }
		return;
	}
	if (_viabilityTimer || _closed) return;
	// The interface went away (Wi-Fi switch, sleep). Give it a short grace period, then give up so the
	// account reconnects on whatever path is available instead of waiting for TCP to time out.
	__weak FDIRCConnection *weakSelf = self;
	_viabilityTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
	dispatch_source_set_timer(_viabilityTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(FDViabilityGrace * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
	dispatch_source_set_event_handler(_viabilityTimer, ^{
		[weakSelf failWithError:[NSError errorWithDomain:FDIRCConnectionErrorDomain
		                                            code:FDIRCConnectionErrorNetworkLost
		                                        userInfo:@{NSLocalizedDescriptionKey: @"The network connection was lost."}]];
	});
	dispatch_resume(_viabilityTimer);
}

/// Reads until the connection ends. The completion runs on _networkQueue; data and the end go to _queue.
- (void)receive
{
	__weak FDIRCConnection *weakSelf = self;
	dispatch_queue_t queue = _queue;
	nw_connection_receive(_connection, 1, 65536, ^(dispatch_data_t content, nw_content_context_t context, bool isComplete, nw_error_t error) {
		FDIRCConnection *strongSelf = weakSelf;
		if (!strongSelf) return;
		if (content) {
			// Copy the bytes and let Network.framework have its buffers back now: held until the delegate's
			// queue gets to them, they keep the receive window shut and the server's queue fills anyway.
			atomic_fetch_add(&strongSelf->_unreadBytes, dispatch_data_get_size(content));
			os_unfair_lock_lock(&strongSelf->_arrivedLock);
			NSMutableData *arrived = strongSelf->_arrived;
			dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
				[arrived appendBytes:buffer length:size];
				return true;
			});
			BOOL schedule = !strongSelf->_takeScheduled;
			strongSelf->_takeScheduled = YES;
			os_unfair_lock_unlock(&strongSelf->_arrivedLock);
			if (schedule) dispatch_async(queue, ^{ [weakSelf takeArrivedData]; });
		}
		if (error || isComplete) {
			dispatch_async(queue, ^{
				FDIRCConnection *connection = weakSelf;
				[connection failWithError:[connection errorFromNetworkError:error]];
			});
		} else if (atomic_load(&strongSelf->_unreadBytes) > FDMaximumUnreadBytes) {
			strongSelf->_receivePaused = YES;
		} else {
			[strongSelf receive];
		}
	});
}

/// On _queue: takes every byte that has arrived so far.
- (void)takeArrivedData
{
	os_unfair_lock_lock(&_arrivedLock);
	NSData *bytes = _arrived;
	_arrived = [NSMutableData data];
	_takeScheduled = NO;
	os_unfair_lock_unlock(&_arrivedLock);
	[self takeData:bytes];
}

/// On _queue: hands the complete lines in bytes to the delegate, then resumes reading if it was paused.
- (void)takeData:(NSData *)bytes
{
	NSUInteger size = bytes.length;
	if (!_closed) {
		[_buffer appendData:bytes];
		[self drainLines];
	}
	NSUInteger unread = atomic_fetch_sub(&_unreadBytes, size) - size;
	if (!_closed && unread < FDMaximumUnreadBytes / 2) {
		__weak FDIRCConnection *weakSelf = self;
		dispatch_async(_networkQueue, ^{
			FDIRCConnection *strongSelf = weakSelf;
			if (strongSelf && strongSelf->_receivePaused) {
				strongSelf->_receivePaused = NO;
				[strongSelf receive];
			}
		});
	}
}

- (void)drainLines
{
	const uint8_t *bytes = _buffer.bytes;
	NSUInteger length = _buffer.length;
	NSUInteger start = 0;
	BOOL received = NO;
	for (NSUInteger i = 0; i < length; i++) {
		if (bytes[i] != '\n') continue;
		NSUInteger end = i;
		if (end > start && bytes[end - 1] == '\r') end--;
		if (end > start) {
			[self.delegate connection:self didReceiveLine:[NSData dataWithBytes:bytes + start length:end - start]];
			received = YES;
			if (_closed) break;
		}
		start = i + 1;
	}
	id<FDIRCConnectionDelegate> delegate = self.delegate;
	if (received && [delegate respondsToSelector:@selector(connectionDidReceiveLines:)]) [delegate connectionDidReceiveLines:self];
	if (_closed) return;
	if (start > 0) [_buffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
	if (_buffer.length > FDMaximumLineLength) {
		[self failWithError:[NSError errorWithDomain:FDIRCConnectionErrorDomain
		                                        code:FDIRCConnectionErrorLineTooLong
		                                    userInfo:@{NSLocalizedDescriptionKey: @"The server sent a line that is too long."}]];
	}
}

- (void)sendLineData:(NSData *)line
{
	if (!_ready || _closed) return;
	NSMutableData *data = [line mutableCopy];
	[data appendBytes:"\r\n" length:2];
	dispatch_data_t content = dispatch_data_create(data.bytes, data.length, _queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
	__weak FDIRCConnection *weakSelf = self;
	dispatch_queue_t queue = _queue;
	nw_connection_send(_connection, content, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t error) {
		if (!error) return;
		dispatch_async(queue, ^{
			FDIRCConnection *connection = weakSelf;
			[connection failWithError:[connection errorFromNetworkError:error]];
		});
	});
}

@end
