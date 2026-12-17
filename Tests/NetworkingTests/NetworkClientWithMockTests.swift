import Foundation
import MockNetworking
// Deliberately not `@testable`: these tests use only what a consuming team can see.
import Networking
import Testing

struct NetworkClientWithMockTests {
    private static func response(
        for request: URLRequest,
        headers: [String: String]? = nil
    ) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!
    }

    private static func url(_ path: String) -> URL {
        URL(string: "https://www.example.com/\(path)")!
    }

    @Test("Requests are recorded in order, with the client's headers and without the routing header")
    func recordsRequests() async throws {
        try await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request))
        }) { mock in
            _ = try await mock.client.request(URLRequest(url: Self.url("first"))).execute()
            _ = try await mock.client.request(URLRequest(url: Self.url("second"))).execute()

            let requests = mock.requests
            #expect(requests.map(\.url) == [Self.url("first"), Self.url("second")])
            for request in requests {
                #expect(request.value(forHTTPHeaderField: "X-Mock-Session-ID") == nil)
                #expect(request.value(forHTTPHeaderField: "User-Agent") != nil)
            }
            // Reading `requests` changes nothing.
            #expect(mock.requests == requests)
        }
    }

    @Test("The handler and the recorded request each see the whole body")
    func recordsBody() async throws {
        let body = Data("request body".utf8)
        try await NetworkClientWithMock.withClient(handler: { request in
            // Echo the body back, so the test can see what the handler was given.
            (request.httpBody ?? Data(), Self.response(for: request))
        }) { mock in
            var request = URLRequest(url: Self.url("body"))
            request.httpMethod = "POST"
            request.httpBody = body

            let echoed = try await mock.client.request(request).execute()

            #expect(echoed == body)
            #expect(mock.requests.first?.httpBody == body)
        }
    }

    @Test("The handler's data is returned to the caller")
    func returnsHandlerData() async throws {
        let data = Data("mocked".utf8)
        try await NetworkClientWithMock.withClient(handler: { request in
            (data, Self.response(for: request))
        }) { mock in
            let returned = try await mock.client.request(URLRequest(url: Self.url("data"))).execute()
            #expect(returned == data)
        }
    }

    @Test("The providers passed in are used by the client")
    func usesProviders() async throws {
        try await NetworkClientWithMock.withClient(
            authorizationProvider: MockAuthorizationProvider(),
            clientAttestationProvider: MockClientAttestationProvider(),
            dPoPProvider: MockDPoPProvider(),
            handler: { request in (Data(), Self.response(for: request)) }
        ) { mock in
            _ = try await mock.client.request(URLRequest(url: Self.url("providers")))
                .withAuthentication(scope: "scope")
                .withClientAttestation()
                .withDPoP()
                .execute()

            let request = try #require(mock.requests.first)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer testBearerToken")
            #expect(request.value(forHTTPHeaderField: "Test-Client-Attestation") == "12345")
            #expect(request.value(forHTTPHeaderField: "Test-DPoP") == "12345")
        }
    }

    @Test("withClient returns what body returns")
    func returnsBodyResult() async throws {
        let value = await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request))
        }) { _ in 42 }
        #expect(value == 42)
    }

    @Test("The mock session is removed when body returns")
    func removesSessionWhenBodyReturns() async throws {
        var escapedClient: NetworkClient?
        await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request))
        }) { mock in
            escapedClient = mock.client
        }

        try await expectNotRegistered(try #require(escapedClient))
    }

    @Test("The mock session is removed, and the error rethrown, when body throws")
    func removesSessionWhenBodyThrows() async throws {
        struct BodyError: Error {}
        var escapedClient: NetworkClient?

        await #expect(throws: BodyError.self) {
            try await NetworkClientWithMock.withClient(handler: { request in
                (Data(), Self.response(for: request))
            }) { mock in
                escapedClient = mock.client
                throw BodyError()
            }
        }

        try await expectNotRegistered(try #require(escapedClient))
    }

    @Test("Clients used in parallel see only their own responses and requests")
    func isolatesParallelClients() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    let data = Data("response \(index)".utf8)
                    try await NetworkClientWithMock.withClient(handler: { request in
                        (data, Self.response(for: request))
                    }) { mock in
                        let url = Self.url("client-\(index)")
                        let returned = try await mock.client.request(URLRequest(url: url)).execute()
                        #expect(returned == data)
                        #expect(mock.requests.map(\.url) == [url])
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test("requestStream yields a request that the code under test started without awaiting")
    func requestStreamWhileLive() async throws {
        try await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request))
        }) { mock in
            let client = mock.client
            // Stands in for code under test that starts a request and returns.
            let unawaited = Task { try await client.request(URLRequest(url: Self.url("unawaited"))).execute() }

            var iterator = mock.requestStream.makeAsyncIterator()
            let request = await iterator.next()

            #expect(request?.url == Self.url("unawaited"))
            _ = try await unawaited.value
        }
    }

    @Test("Callers isolated to an actor can capture non-Sendable state in body")
    @MainActor
    func runsBodyInCallersIsolation() async throws {
        final class Counter { var value = 0 }
        let counter = Counter()

        try await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request))
        }) { mock in
            _ = try await mock.client.request(URLRequest(url: Self.url("isolation"))).execute()
            counter.value += 1
        }

        #expect(counter.value == 1)
    }

    /// Expects a request on `client` to fail because its mock session has been removed.
    private func expectNotRegistered(_ client: NetworkClient) async throws {
        let error = try await #require(throws: URLError.self) {
            try await client.request(URLRequest(url: Self.url("after-removal"))).execute()
        }
        #expect(error.code == .unsupportedURL)
        #expect(error.localizedDescription.contains("is not registered"))
    }
}
