import Foundation

/// NetworkClient
///
/// NetworkClient is an actor that makes network requests through `makeRequest`. Authorization,
/// client attestation and DPoP providers are set at initialisation or with the `set` methods.
///
///  NetworkClient wrappers need to extend NetworkClientProtocol so that the execute() on the builder goes through the makeRequest they are implementing.
public actor NetworkClient: NetworkClientProtocol {
    private(set) public var authorizationProvider: AuthorizationProvider?
    private(set) public var clientAttestationProvider: ClientAttestationProvider?
    private(set) public var dPoPProvider: DPoPProvider?

    private let session: URLSession
    
    #if DEBUG
        nonisolated var debugSession: URLSession {
            session
        }
    #endif
    
    /// Convenience initialiser that creates a new`URLSessionConfiguration.default`
    ///
    /// - Parameters:
    ///   - authorizationProvider: Optional authorization provider.
    ///   - clientAttestationProvider: Optional client attestation provider.
    ///   - dPoPProvider: Optional DPoP provider.
    public init(
        authorizationProvider: AuthorizationProvider? = nil,
        clientAttestationProvider: ClientAttestationProvider? = nil,
        dPoPProvider: DPoPProvider? = nil
    ) {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .useProtocolCachePolicy
        self.init(
            configuration: config,
            authorizationProvider: authorizationProvider,
            clientAttestationProvider: clientAttestationProvider,
            dPoPProvider: dPoPProvider
        )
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
    ///   - authorizationProvider: Optional authorization provider.
    ///   - clientAttestationProvider: Optional client attestation provider.
    ///   - dPoPProvider: Optional DPoP provider.
    public init(
        urlCache: URLCache,
        authorizationProvider: AuthorizationProvider? = nil,
        clientAttestationProvider: ClientAttestationProvider? = nil,
        dPoPProvider: DPoPProvider? = nil
    ) {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .useProtocolCachePolicy
        config.urlCache = urlCache
        self.init(
            configuration: config,
            authorizationProvider: authorizationProvider,
            clientAttestationProvider: clientAttestationProvider,
            dPoPProvider: dPoPProvider
        )
    }
    
    /// Creates a client on the given configuration, requiring TLS 1.2 or later.
    ///
    /// Certificate pinning is not done here: apps configure it through
    /// `NSAppTransportSecurity` / `NSPinnedDomains` in their `Info.plist`.
    ///
    /// Any `httpAdditionalHeaders` already on `configuration` are kept, and `User-Agent` is added
    /// to them. A `User-Agent` already in them is kept rather than replaced; matching is case sensitive.
    ///
    /// This is `package` rather than `public` so that `MockNetworking` can build a client on a
    /// mock session, without letting apps pass a configuration of their own.
    ///
    /// - Parameters:
    ///   - configuration: URLSessionConfiguration
    ///   - authorizationProvider: Optional authorization provider.
    ///   - clientAttestationProvider: Optional client attestation provider.
    ///   - dPoPProvider: Optional DPoP provider.
    package init(
        configuration: URLSessionConfiguration,
        authorizationProvider: AuthorizationProvider? = nil,
        clientAttestationProvider: ClientAttestationProvider? = nil,
        dPoPProvider: DPoPProvider? = nil
    ) {
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let httpAdditionalHeaders = configuration.httpAdditionalHeaders {
            configuration.httpAdditionalHeaders = httpAdditionalHeaders.merging(["User-Agent": UserAgent.current.description]) { lhs, _ in lhs}
        } else {
            configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.current.description]
        }

        self.session = .init(configuration: configuration)
        self.authorizationProvider = authorizationProvider
        self.clientAttestationProvider = clientAttestationProvider
        self.dPoPProvider = dPoPProvider
    }

    /// Updates the authorization provider for the shared client with no impact on already running requests.
    ///
    /// - Parameter authorizationProvider: The new provider, or nil to remove it.
    /// - Returns: The client, so calls can be chained.
    @discardableResult public func set(authorizationProvider: AuthorizationProvider?) -> Self {
        self.authorizationProvider = authorizationProvider
        return self
    }

    /// Updates the client attestation provider for the shared client with no impact on already running requests.
    ///
    /// - Parameter clientAttestationProvider: The new provider, or nil to remove it.
    /// - Returns: The client, so calls can be chained.
    @discardableResult public func set(clientAttestationProvider: ClientAttestationProvider?) -> Self {
        self.clientAttestationProvider = clientAttestationProvider
        return self
    }

    /// Updates the DPoP provider for the shared client with no impact on already running requests.
    ///
    /// - Parameter dPoPProvider: The new provider, or nil to remove it.
    /// - Returns: The client, so calls can be chained.
    @discardableResult public func set(dPoPProvider: DPoPProvider?) -> Self {
        self.dPoPProvider = dPoPProvider
        return self
    }

    /// `makeRequest` method for making network requests has a single parameter of type `NetworkRequest` and returns `Data`
    ///  Meant to be used through the .execute() function and not to be called directly
    ///
    ///  Authorization, client attestation and DPoP providers are read before any work is done to build and execute the
    ///  request. This guarantees that updates to providers that are made whilst the request is processed do not affect it.
    ///
    ///  Requests that require an authorization, client attestation or DPoP provider must not be started before the providers
    ///  have been assigned.
    ///
    ///  Example:
    ///  try await networkClient.request(URLRequest).withAuthentication().withClientAttestation().withDPoP().execute()
    ///
    /// - Parameters:
    ///   - request: ``NetworkRequest`` for the network request
    /// - Returns: ``Data`` the response data from the endpoint
    public func makeRequest(_ request: NetworkRequest) async throws -> Data {
        // These copy operations are redundant, the intention is to make
        // it obvious that all providers are copied before any asynchronous
        // calls.
        let authorizationProvider = authorizationProvider
        let clientAttestationProvider = clientAttestationProvider
        let dPoPProvider = dPoPProvider

        let urlRequest = try await NetworkClient.configureRequestHeaders(
            for: request,
            authorizationProvider: authorizationProvider,
            clientAttestationProvider: clientAttestationProvider,
            dPoPProvider: dPoPProvider
        )

        let (data, response) = try await session.data(for: urlRequest)
        
        if let httpResponse = response as? HTTPURLResponse {
            guard httpResponse.isSuccessful else {
                throw ServerError(endpoint: urlRequest.url?.pathComponents.last,
                                  errorCode: httpResponse.statusCode,
                                  response: data)
            }
        }
        
        return data
    }
    
    private static func configureRequestHeaders(
        for request: NetworkRequest,
        authorizationProvider: AuthorizationProvider?,
        clientAttestationProvider: ClientAttestationProvider?,
        dPoPProvider: DPoPProvider?
    ) async throws -> URLRequest {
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
