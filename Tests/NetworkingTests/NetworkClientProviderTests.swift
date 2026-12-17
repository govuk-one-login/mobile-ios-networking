import Foundation
import MockNetworking
@testable import Networking
import Testing

/// Tests for changing a client's providers after it is created, and for each request using the
/// providers that were set when it started.
///
/// There are no tests for a request whose provider has been removed with `set(...: nil)`: that
/// path calls `assertionFailure`, which stops a Debug test run.
struct NetworkClientProviderTests {
    private static let ok: IsolatedMockURLProtocol.Handler = { _ in
        (Data("ok".utf8), HTTPURLResponse(statusCode: 200))
    }
}

// MARK: - Initialisers

extension NetworkClientProviderTests {
    @Test
    func init_storesProviders() async {
        let client = NetworkClient(
            authorizationProvider: StubAuthorizationProvider(token: "token"),
            clientAttestationProvider: StubClientAttestationProvider(value: "attestation"),
            dPoPProvider: StubDPoPProvider(value: "dpop")
        )

        await Self.expectProviders(of: client, token: "token", attestation: "attestation", dPoP: "dpop")
    }

    @Test
    func initWithURLCache_storesProviders() async {
        let client = NetworkClient(
            urlCache: URLCache(memoryCapacity: 0, diskCapacity: 0),
            authorizationProvider: StubAuthorizationProvider(token: "token"),
            clientAttestationProvider: StubClientAttestationProvider(value: "attestation"),
            dPoPProvider: StubDPoPProvider(value: "dpop")
        )

        await Self.expectProviders(of: client, token: "token", attestation: "attestation", dPoP: "dpop")
    }

    @Test
    func init_withoutProviders_hasNone() async {
        let client = NetworkClient()

        #expect(await client.authorizationProvider == nil)
        #expect(await client.clientAttestationProvider == nil)
        #expect(await client.dPoPProvider == nil)
    }

    /// Checks that `client` holds the stub providers with the given values.
    private static func expectProviders(
        of client: NetworkClient,
        token: String,
        attestation: String,
        dPoP: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let authorization = await client.authorizationProvider as? StubAuthorizationProvider
        let clientAttestation = await client.clientAttestationProvider as? StubClientAttestationProvider
        let dPoPProvider = await client.dPoPProvider as? StubDPoPProvider
        #expect(authorization?.token == token, sourceLocation: sourceLocation)
        #expect(clientAttestation?.value == attestation, sourceLocation: sourceLocation)
        #expect(dPoPProvider?.value == dPoP, sourceLocation: sourceLocation)
    }
}

// MARK: - set

extension NetworkClientProviderTests {
    @Test
    func setAuthorizationProvider_replacesProvider() async throws {
        try await NetworkClientWithMock.withClient(
            authorizationProvider: StubAuthorizationProvider(token: "first"),
            handler: Self.ok
        ) { mock in
            await mock.client.set(authorizationProvider: StubAuthorizationProvider(token: "second"))

            _ = try await mock.client.request(.example).withAuthentication(scope: "scope").execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer second")
        }
    }

    @Test
    func setClientAttestationProvider_replacesProvider() async throws {
        try await NetworkClientWithMock.withClient(
            clientAttestationProvider: StubClientAttestationProvider(value: "first"),
            handler: Self.ok
        ) { mock in
            await mock.client.set(clientAttestationProvider: StubClientAttestationProvider(value: "second"))

            _ = try await mock.client.request(.example).withClientAttestation().execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: StubClientAttestationProvider.header) == "second")
        }
    }

    @Test
    func setDPoPProvider_replacesProvider() async throws {
        try await NetworkClientWithMock.withClient(
            dPoPProvider: StubDPoPProvider(value: "first"),
            handler: Self.ok
        ) { mock in
            await mock.client.set(dPoPProvider: StubDPoPProvider(value: "second"))

            _ = try await mock.client.request(.example).withDPoP().execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: StubDPoPProvider.header) == "second")
        }
    }

    @Test
    func set_onClientCreatedWithoutProviders_makesThemAvailable() async throws {
        try await NetworkClientWithMock.withClient(handler: Self.ok) { mock in
            await mock.client
                .set(authorizationProvider: StubAuthorizationProvider(token: "token"))
                .set(clientAttestationProvider: StubClientAttestationProvider(value: "attestation"))
                .set(dPoPProvider: StubDPoPProvider(value: "dpop"))

            _ = try await mock.client.request(.example)
                .withAuthentication(scope: "scope")
                .withClientAttestation()
                .withDPoP()
                .execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            #expect(request.value(forHTTPHeaderField: StubClientAttestationProvider.header) == "attestation")
            #expect(request.value(forHTTPHeaderField: StubDPoPProvider.header) == "dpop")
        }
    }

    @Test
    func set_returnsTheSameClient() async {
        let client = NetworkClient()

        let afterAuthorization = await client.set(authorizationProvider: StubAuthorizationProvider(token: "token"))
        let afterAttestation = await client.set(clientAttestationProvider: StubClientAttestationProvider(value: "a"))
        let afterDPoP = await client.set(dPoPProvider: StubDPoPProvider(value: "d"))

        #expect(afterAuthorization === client)
        #expect(afterAttestation === client)
        #expect(afterDPoP === client)
    }

    @Test
    func setNil_removesProviders() async {
        let client = NetworkClient(
            authorizationProvider: StubAuthorizationProvider(token: "token"),
            clientAttestationProvider: StubClientAttestationProvider(value: "a"),
            dPoPProvider: StubDPoPProvider(value: "d")
        )

        await client
            .set(authorizationProvider: nil)
            .set(clientAttestationProvider: nil)
            .set(dPoPProvider: nil)

        #expect(await client.authorizationProvider == nil)
        #expect(await client.clientAttestationProvider == nil)
        #expect(await client.dPoPProvider == nil)
    }

    /// A builder made before a provider is set still uses the new provider, because every holder
    /// shares one client. If `NetworkClient` were a value type, the builder would keep its own
    /// copy with the old provider.
    @Test
    func set_isSeenByBuilderCreatedEarlier() async throws {
        try await NetworkClientWithMock.withClient(
            authorizationProvider: StubAuthorizationProvider(token: "first"),
            handler: Self.ok
        ) { mock in
            let builder = await mock.client.request(.example).withAuthentication(scope: "scope")

            await mock.client.set(authorizationProvider: StubAuthorizationProvider(token: "second"))

            _ = try await builder.execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer second")
        }
    }
}

// MARK: - Snapshotting

extension NetworkClientProviderTests {
    /// Providers changed while a request waits for its authorization token do not affect that
    /// request, which keeps the ones set when it started. The next request uses the new ones.
    ///
    /// The client attestation and DPoP headers are what show the snapshot works: those providers
    /// are read after the wait, so without it the request would use the new ones. The
    /// `"Bearer first"` check cannot fail on its own, because the token comes from the provider
    /// that is waiting, which was read before the change.
    @Test(.timeLimit(.minutes(1)))
    func providersChangedDuringRequest_doNotAffectIt() async throws {
        let gate = Gate()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let gatedProvider = GatedAuthorizationProvider(
            token: "first",
            started: startedContinuation,
            gate: gate
        )

        try await NetworkClientWithMock.withClient(
            authorizationProvider: gatedProvider,
            clientAttestationProvider: StubClientAttestationProvider(value: "first"),
            dPoPProvider: StubDPoPProvider(value: "first"),
            handler: Self.ok
        ) { mock in
            let client = mock.client
            let inFlight = Task {
                try await client.request(.example)
                    .withAuthentication(scope: "scope")
                    .withClientAttestation()
                    .withDPoP()
                    .execute()
            }

            // Wait until the request is suspended in `fetchToken`, then change every provider.
            var iterator = started.makeAsyncIterator()
            _ = await iterator.next()

            await client
                .set(authorizationProvider: StubAuthorizationProvider(token: "second"))
                .set(clientAttestationProvider: StubClientAttestationProvider(value: "second"))
                .set(dPoPProvider: StubDPoPProvider(value: "second"))

            await gate.open()
            _ = try await inFlight.value

            _ = try await client.request(.example)
                .withAuthentication(scope: "scope")
                .withClientAttestation()
                .withDPoP()
                .execute()

            let requests = mock.requests
            try #require(requests.count == 2)

            #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer first")
            #expect(requests[0].value(forHTTPHeaderField: StubClientAttestationProvider.header) == "first")
            #expect(requests[0].value(forHTTPHeaderField: StubDPoPProvider.header) == "first")

            #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer second")
            #expect(requests[1].value(forHTTPHeaderField: StubClientAttestationProvider.header) == "second")
            #expect(requests[1].value(forHTTPHeaderField: StubDPoPProvider.header) == "second")
        }
    }
}

// MARK: - Test doubles

private struct StubAuthorizationProvider: AuthorizationProvider {
    let token: String

    func fetchToken(withScope scope: String) async throws -> String {
        token
    }
}

private struct StubClientAttestationProvider: ClientAttestationProvider {
    static let header = "Stub-Client-Attestation"
    let value: String

    func fetchClientAttestation() async throws -> [String: String] {
        [Self.header: value]
    }
}

private struct StubDPoPProvider: DPoPProvider {
    static let header = "Stub-DPoP"
    let value: String

    func fetchDPoP() async throws -> [String: String] {
        [Self.header: value]
    }
}

/// An authorization provider that signals `started` when asked for a token, then waits for
/// `gate` to open before returning it.
private struct GatedAuthorizationProvider: AuthorizationProvider {
    let token: String
    let started: AsyncStream<Void>.Continuation
    let gate: Gate

    func fetchToken(withScope scope: String) async throws -> String {
        started.yield()
        await gate.wait()
        return token
    }
}

/// Suspends callers of `wait()` until `open()` is called. Once open it stays open.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
