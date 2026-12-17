import Foundation

/// NetworkClient
///
/// `NetworkClient` is a class with one public async throwing method called `makeRequest` which handles network requests and returns `Data`.
///
///  NetworkClient wrappers need to extend NetworkClientProtocol so that the execute() on the builder goes through the makeRequest they are implementing.
public struct NetworkClient: NetworkClientProtocol {
    public var authorizationProvider: AuthorizationProvider?
    public var clientAttestationProvider: ClientAttestationProvider?
    public var dPoPProvider: DPoPProvider?
    
    private let session: URLSession
    
    #if DEBUG
        var debugSession: URLSession {
            session
        }
    #endif
    
    /// Convenience initialiser that uses the `URLSessionConfiguration.default` singleton
    public init() {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .useProtocolCachePolicy
        self.init(configuration: config)
    }
    
    /// Creates a client that stores responses in the given cache instead of `URLCache.shared`.
    ///
    /// Use this to keep a set of responses (for example certificate revocation lists) in a cache
    /// that other app traffic cannot evict from, and whose capacity and location you control.
    /// The caller keeps its own reference to `urlCache`, so it can also inspect stored responses
    /// without making a request.
    ///
    /// Requests use `.useProtocolCachePolicy`, so the server's HTTP caching headers decide
    /// whether a stored response is reused or revalidated. Set a different `cachePolicy` on an
    /// individual `URLRequest` to override this.
    ///
    /// A disk cache does not store a single response larger than roughly 5% of its
    /// `diskCapacity`, so size it well above the largest response you expect.
    ///
    /// - Parameters:
    ///   - urlCache: The cache to store responses in.
    public init(urlCache: URLCache) {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .useProtocolCachePolicy
        config.urlCache = urlCache
        self.init(configuration: config)
    }
    
    /// Initialiser sets the `URLSessionConfiguration` and certificate pinning.
    ///
    /// For iOS 14 and later, certificates are pinned using `NSAppTransportSecurity`.
    /// Earlier versions of iOS use `SSLPinningDelegate` which conforms to `URLSessionDelegate` protocol to handle certificate pinning.
    ///
    /// Any `httpAdditionalHeaders` already on `configuration` are kept, and `User-Agent` is added
    /// to them. A `User-Agent` already in them is kept rather than replaced.
    ///
    /// This is `package` rather than `public` so that `MockNetworking` can build a client on a
    /// mock session, without letting apps pass a configuration of their own.
    ///
    /// - Parameters:
    ///   - configuration: URLSessionConfiguration
    ///
    package init(configuration: URLSessionConfiguration) {
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let httpAdditionalHeaders = configuration.httpAdditionalHeaders {
            configuration.httpAdditionalHeaders = httpAdditionalHeaders.merging(["User-Agent": UserAgent.current.description]) { lhs, _ in lhs}
        } else {
            configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.current.description]
        }

        #if DEBUG
        print(configuration.httpAdditionalHeaders!)
        #endif
        session = .init(configuration: configuration)
    }
    
    /// `makeRequest` method for making network requests has a single parameter of type `NetworkRequest` and returns `Data`
    ///  Meant to be used through the .execute() function and not to be called directly
    ///  Example:
    ///  networkClient.request(URLRequest).withAuthentication().withClientAttestation().withDPoP().execute()
    ///
    /// - Parameters:
    ///   - request: ``NetworkRequest`` for the network request
    /// - Returns: ``Data`` the response data from the endpoint
    public func makeRequest(_ request: NetworkRequest) async throws -> Data {
        let urlRequest = try await configureRequestHeaders(for: request)
 
        let (data, response) = try await session.data(for: urlRequest)
        
        if let httpResponse = response as? HTTPURLResponse {
            #if DEBUG
            print("network status code: \(httpResponse.statusCode)")
            print("absolute path", httpResponse.url?.absoluteString ?? "")
            print("last path component", httpResponse.url?.pathComponents.last ?? "")
            #endif
            guard httpResponse.isSuccessful else {
                throw ServerError(endpoint: urlRequest.url?.pathComponents.last,
                                  errorCode: httpResponse.statusCode,
                                  response: data)
            }
        }
        
        return data
    }
    
    private func configureRequestHeaders(for request: NetworkRequest) async throws -> URLRequest {
        var urlRequest = request.urlRequest
        
        /// Add authorization header if auth scope provided
        if let scope = request.authScope {
            guard let authorizationProvider else {
                assertionFailure("Authorization provider not present")
                throw NetworkClientError.authorizationProviderNotPresent
            }
            let authorizationToken = try await authorizationProvider.fetchToken(withScope: scope)
            urlRequest = urlRequest.authorized(with: authorizationToken)
        }
        
        /// Add client attestation headers if required
        if request.requiresClientAttestation {
            guard let clientAttestationProvider else {
                assertionFailure("Client attestation provider not present")
                throw NetworkClientError.clientAttestationProviderNotPresent
            }
            let attestationHeaders = try await clientAttestationProvider.fetchClientAttestation()
            urlRequest = urlRequest.setHeaderValues(attestationHeaders)
        }
        
        /// Add DPoP header if required
        if request.requiresDPoP {
            guard let dPoPProvider else {
                assertionFailure("DPoP provider not present")
                throw NetworkClientError.dPoPProviderNotPresent
            }
            let dPoPHeaders = try await dPoPProvider.fetchDPoP()
            urlRequest = urlRequest.setHeaderValues(dPoPHeaders)
        }
        
        return urlRequest
    }
}
