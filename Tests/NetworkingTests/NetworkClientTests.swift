import Foundation
import MockNetworking
@testable import Networking
import Testing

struct NetworkClientTests {
    let authorizationProvider = MockAuthorizationProvider()
    let clientAttestationProvider = MockClientAttestationProvider()
    let dPoPProvider = MockDPoPProvider()

    /// Runs `body` with a client that uses this suite's providers and sends its requests only to
    /// `handler`.
    private func withClient(
        handler: @escaping IsolatedMockURLProtocol.Handler,
        body: (NetworkClientWithMock) async throws -> Void
    ) async throws {
        try await NetworkClientWithMock.withClient(
            authorizationProvider: authorizationProvider,
            clientAttestationProvider: clientAttestationProvider,
            dPoPProvider: dPoPProvider,
            handler: handler,
            body: body
        )
    }

    /// A handler that returns `data` with a status of 200.
    private static func respond(with data: Data) -> IsolatedMockURLProtocol.Handler {
        { _ in (data, HTTPURLResponse(statusCode: 200)) }
    }
}

extension NetworkClientTests {
    @Test
    func tlsVersion() {
        let configuration = URLSessionConfiguration.default

        _ = NetworkClient(configuration: configuration)

        #expect(configuration.tlsMinimumSupportedProtocolVersion == .TLSv12)
    }

    @Test
    func initialisation_UsesProtocolCachePolicy() {
        let configuration = URLSessionConfiguration.default

        _ = NetworkClient(configuration: configuration)

        #expect(configuration.requestCachePolicy == .useProtocolCachePolicy)
    }

    @Test
    func convenienceInit_assertConfiguration() {
        let sut = NetworkClient()
        let config = sut.debugSession.configuration

        #expect(config.requestCachePolicy == .useProtocolCachePolicy)
        #expect(config.urlCache != nil)
        #expect(config.httpCookieStorage != nil)
    }

    @Test
    func makeRequest_returnsData() async throws {
        let firstData = Data("{ testResult \(Date())}".utf8)
        let secondData = Data("{ testResult \(Date())}".utf8)
        let responses = ResponseQueue([
            (firstData, HTTPURLResponse(statusCode: 200)),
            (secondData, HTTPURLResponse(statusCode: 200))
        ])
        try await withClient(handler: { _ in try await responses.next() }) { mock in
            let firstResponse = try await mock.client.request(.example).execute()
            #expect(firstResponse == firstData)

            let secondResponse = try await mock.client.request(.example).execute()
            #expect(secondResponse == secondData)
        }
    }

    @Test
    func makeRequest_returnsServerError() async throws {
        try await withClient(handler: { _ in (Data(), HTTPURLResponse(statusCode: 404)) }) { mock in
            let error = await #expect(throws: ServerError.self) {
                try await mock.client.request(.example).execute()
            }
            #expect(error?.errorCode == 404)
        }
    }

    @Test
    func makeAuthorizedRequest_attachesAuthorizationToken() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        try await withClient(handler: Self.respond(with: data)) { mock in
            // WHEN I make an authorized request
            let returnedData = try await mock.client.request(.example).withAuthentication(scope: "testScope").execute()
            #expect(returnedData == data)
            // THEN the correct scope is requested
            #expect(await authorizationProvider.fetchedTokenScope == "testScope")
            // AND the access token is attached
            #expect(mock.requests.count == 1)
            let request = try #require(mock.requests.first)
            let bearerToken = request.value(forHTTPHeaderField: "Authorization")
            #expect(bearerToken == "Bearer testBearerToken")
            let userAgent = request.allHTTPHeaderFields?["User-Agent"]
            #expect(userAgent == UserAgent().description)
        }
    }

    @Test
    func makeAttestationRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        try await withClient(handler: Self.respond(with: data)) { mock in
            // WHEN I make an attestation request
            let returnedData = try await mock.client.request(.example).withClientAttestation().execute()
            #expect(returnedData == data)
            // THEN the attestation headers are attached
            #expect(mock.requests.count == 1)
            let request = try #require(mock.requests.first)
            let clientHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation")
            #expect(clientHeader == "12345")
            let popHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation-PoP")
            #expect(popHeader == "12345")

            let userAgent = request.allHTTPHeaderFields?["User-Agent"]
            #expect(userAgent == UserAgent().description)
        }
    }

    @Test
    func makeDPoPRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        try await withClient(handler: Self.respond(with: data)) { mock in
            // WHEN I make a dPoP request
            let returnedData = try await mock.client.request(.example).withDPoP().execute()
            #expect(returnedData == data)
            // THEN the dPoP headers are attached
            #expect(mock.requests.count == 1)
            let request = try #require(mock.requests.first)
            let dPoPHeader = request.value(forHTTPHeaderField: "Test-DPoP")
            #expect(dPoPHeader == "12345")

            let userAgent = request.allHTTPHeaderFields?["User-Agent"]
            #expect(userAgent == UserAgent().description)
        }
    }

    @Test
    func makeAuthAndAttestationRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        try await withClient(handler: Self.respond(with: data)) { mock in
            // WHEN I make a request with multiple headers
            let returnedData = try await mock.client.request(.example)
                .withAuthentication(scope: "testScope")
                .withClientAttestation()
                .withDPoP()
                .execute()
            #expect(returnedData == data)
            // THEN all the headers are attached
            #expect(mock.requests.count == 1)
            let request = try #require(mock.requests.first)
            let dPoPHeader = request.value(forHTTPHeaderField: "Test-DPoP")
            #expect(dPoPHeader == "12345")
            let clientHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation")
            #expect(clientHeader == "12345")
            let popHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation-PoP")
            #expect(popHeader == "12345")
            let bearerToken = request.value(forHTTPHeaderField: "Authorization")
            #expect(bearerToken == "Bearer testBearerToken")

            let userAgent = request.allHTTPHeaderFields?["User-Agent"]
            #expect(userAgent == UserAgent().description)
        }
    }
}

/// Hands out a fixed list of responses in order, one per request.
private actor ResponseQueue {
    struct Exhausted: Error {}

    private var responses: [(data: Data, response: URLResponse)]

    init(_ responses: [(data: Data, response: URLResponse)]) {
        self.responses = responses
    }

    func next() throws -> (data: Data, response: URLResponse) {
        guard !responses.isEmpty else { throw Exhausted() }
        return responses.removeFirst()
    }
}
