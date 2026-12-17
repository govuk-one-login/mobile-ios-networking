import Foundation
import Networking

/// A real `NetworkClient` whose requests go to a mock handler instead of the network.
///
/// Use it to test what `NetworkClient` itself does, such as the headers it adds and the errors it
/// throws for a response. To test your own code without `NetworkClient`'s behaviour, give that
/// code a fake that conforms to `NetworkClientProtocol` instead.
///
/// Each client has a mock session of its own, so tests that use it can run in parallel. Create
/// one with ``withClient(simulatedDelay:authorizationProvider:clientAttestationProvider:dPoPProvider:handler:isolation:body:)``,
/// which removes the mock session when `body` returns or throws:
///
/// ```swift
/// try await NetworkClientWithMock.withClient(handler: { request in
///     (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
///                                       httpVersion: nil, headerFields: nil)!)
/// }) { mock in
///     let data = try await mock.client.request(URLRequest(url: url)).execute()
///     #expect(mock.requests.count == 1)
/// }
/// ```
///
/// The handler and the recorded requests work as described for ``IsolatedMockURLProtocol``:
/// every request reaches the handler, and responses are not stored in a `URLCache`.
public struct NetworkClientWithMock: Sendable {
    /// The client under test. Its requests all go to the handler.
    public let client: NetworkClient

    private let mockSession: IsolatedMockURLProtocol.MockSession

    /// Every request `client` has made so far, in the order they started, with all the headers it
    /// set, apart from a routing header that is removed.
    ///
    /// Each read returns a snapshot and changes nothing, so it can be read any number of times.
    ///
    /// A request's body is in `httpBody`. It is a copy of its own, so the handler reading the body
    /// does not change it here.
    public var requests: [URLRequest] { mockSession.requests }

    /// Yields each request `client` makes as it starts, in the same order as ``requests``.
    ///
    /// Use it to wait for a request that the code under test starts without awaiting:
    ///
    /// ```swift
    /// startSync(using: mock.client)   // Starts a request and returns.
    /// var iterator = mock.requestStream.makeAsyncIterator()
    /// let request = await iterator.next()
    /// ```
    ///
    /// It finishes when the mock session is removed, after `body` returns, so a `for await` loop
    /// over it inside `body` does not end by itself: break out of it. Iterate it from one task
    /// only.
    public var requestStream: AsyncStream<URLRequest> { mockSession.requestStream }

    private init(client: NetworkClient, mockSession: IsolatedMockURLProtocol.MockSession) {
        self.client = client
        self.mockSession = mockSession
    }

    /// Runs `body` with a `NetworkClient` whose requests all go to `handler`, then removes the
    /// mock session.
    ///
    /// The mock session is removed when `body` returns or throws. A request that starts after
    /// that, for example from a task `body` started without waiting for it, fails with
    /// `URLError(.unsupportedURL)`. Don't keep the `NetworkClientWithMock`, or its `client`, for
    /// use after `body` returns.
    ///
    /// - Parameters:
    ///   - simulatedDelay: How long to wait, in seconds, before calling `handler`. Defaults to
    ///     no delay.
    ///   - authorizationProvider: Set as the client's `authorizationProvider`. Defaults to `nil`.
    ///   - clientAttestationProvider: Set as the client's `clientAttestationProvider`. Defaults
    ///     to `nil`.
    ///   - dPoPProvider: Set as the client's `dPoPProvider`. Defaults to `nil`.
    ///   - handler: Called for each request. Return the data and response to deliver, or throw
    ///     to fail the request. See ``IsolatedMockURLProtocol/makeSession(simulatedDelay:cacheStoragePolicy:handler:)``
    ///     for how a thrown error reaches the caller.
    ///   - isolation: The actor `body` runs on. Leave it out to use the caller's.
    ///   - body: The test. It receives the client and the requests it records.
    /// - Returns: Whatever `body` returns.
    public static func withClient<Value>(
        simulatedDelay: TimeInterval = .zero,
        authorizationProvider: (any AuthorizationProvider)? = nil,
        clientAttestationProvider: (any ClientAttestationProvider)? = nil,
        dPoPProvider: (any DPoPProvider)? = nil,
        handler: @escaping IsolatedMockURLProtocol.Handler,
        isolation: isolated (any Actor)? = #isolation,
        body: (NetworkClientWithMock) async throws -> Value
    ) async rethrows -> Value {
        let mockSession = IsolatedMockURLProtocol.makeSession(
            simulatedDelay: simulatedDelay,
            handler: handler
        )
        defer { IsolatedMockURLProtocol.removeSession(mockSession) }

        let client = NetworkClient(
            configuration: mockSession.session.configuration,
            authorizationProvider: authorizationProvider,
            clientAttestationProvider: clientAttestationProvider,
            dPoPProvider: dPoPProvider
        )

        return try await body(NetworkClientWithMock(client: client, mockSession: mockSession))
    }
}
