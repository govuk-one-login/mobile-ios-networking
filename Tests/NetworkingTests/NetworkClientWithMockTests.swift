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

    @Test("Every request reaches the handler, even when the response is cacheable")
    func doesNotAnswerFromCache() async throws {
        try await NetworkClientWithMock.withClient(handler: { request in
            (Data(), Self.response(for: request, headers: ["Cache-Control": "max-age=3600"]))
        }) { mock in
            let request = URLRequest(url: Self.url("not-cached"))
            _ = try await mock.client.request(request).execute()
            _ = try await mock.client.request(request).execute()

            #expect(mock.requests.count == 2)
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

struct IsolatedMockURLProtocolTests {
    private static let url = URL(string: "https://www.example.com/mock")!

    private static func makeSession() -> IsolatedMockURLProtocol.MockSession {
        IsolatedMockURLProtocol.makeSession { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test("requests can still be read after the session is removed")
    func requestsSurviveRemoval() async throws {
        let mock = Self.makeSession()
        _ = try await mock.session.data(from: Self.url)

        IsolatedMockURLProtocol.removeSession(mock.session)

        #expect(mock.requests.map(\.url) == [Self.url])
    }

    @Test("requestStream yields the same requests as requests, and finishes when the session is removed")
    func requestStreamMatchesRequests() async throws {
        let mock = Self.makeSession()
        _ = try await mock.session.data(from: Self.url)
        _ = try await mock.session.data(from: Self.url.appending(path: "2"))

        IsolatedMockURLProtocol.removeSession(mock.session)

        var streamed: [URLRequest] = []
        for await request in mock.requestStream {
            streamed.append(request)
        }
        #expect(streamed == mock.requests)
        #expect(streamed.count == 2)
    }

    @Test("With storage allowed, a response is stored in the session's own cache, and later requests still reach the handler")
    func cacheStorageAllowed() async throws {
        // URLSession does not store a response with an empty body.
        let mock = IsolatedMockURLProtocol.makeSession(cacheStoragePolicy: .allowed) { request in
            (Data("body".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                     headerFields: ["Cache-Control": "max-age=3600"])!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }
        let request = URLRequest(url: Self.url)

        _ = try await mock.session.data(for: request)
        _ = try await mock.session.data(for: request)

        let cache = try #require(mock.session.configuration.urlCache)
        #expect(cache !== URLCache.shared)
        #expect(cache.cachedResponse(for: request) != nil)
        #expect(mock.requests.count == 2)
    }

    /// A session whose handler returns the request's `httpBody` as the response data.
    private static func makeEchoSession() -> IsolatedMockURLProtocol.MockSession {
        IsolatedMockURLProtocol.makeSession { request in
            (request.httpBody ?? Data(),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// Larger than the 64 KiB read buffer, so the body is read in several parts.
    private static let largeBody = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })

    @Test("The handler and the recorded request each get their own copy of the body, in httpBody")
    func bodyIsCopiedForHandlerAndRecord() async throws {
        let mock = Self.makeEchoSession()
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }
        var request = URLRequest(url: Self.url)
        request.httpMethod = "POST"
        request.httpBody = Self.largeBody

        let (echoed, _) = try await mock.session.data(for: request)

        #expect(echoed == Self.largeBody)
        let recorded = try #require(mock.requests.first)
        #expect(recorded.httpBody == Self.largeBody)
        #expect(recorded.httpBodyStream == nil)
        // Reading it again gives the same body: nothing has been used up.
        #expect(recorded.httpBodyData() == Self.largeBody)
        #expect(mock.requests.first?.httpBody == Self.largeBody)
    }

    @Test("A body uploaded from a file is recorded in httpBody")
    func bodyFromFileUpload() async throws {
        let mock = Self.makeEchoSession()
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Self.largeBody.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var request = URLRequest(url: Self.url)
        request.httpMethod = "POST"

        let (echoed, _) = try await mock.session.upload(for: request, fromFile: file)

        #expect(echoed == Self.largeBody)
        #expect(mock.requests.first?.httpBody == Self.largeBody)
    }

    @Test("A request without a body is recorded without one")
    func noBody() async throws {
        let mock = Self.makeEchoSession()
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }

        _ = try await mock.session.data(from: Self.url)

        let recorded = try #require(mock.requests.first)
        #expect(recorded.httpBody == nil)
        #expect(recorded.httpBodyStream == nil)
    }

    @Test("Removing a session twice does nothing the second time")
    func removingTwiceIsHarmless() {
        let mock = Self.makeSession()
        IsolatedMockURLProtocol.removeSession(mock.session)
        IsolatedMockURLProtocol.removeSession(mock.session)
    }

    @Test("A request without the routing header fails instead of reaching the network")
    func missingHeaderFails() async throws {
        let mock = Self.makeSession()
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }
        let configuration = mock.session.configuration
        configuration.httpAdditionalHeaders = [:]

        let error = try await #require(throws: URLError.self) {
            try await URLSession(configuration: configuration).data(from: Self.url)
        }
        #expect(error.code == .unsupportedURL)
        #expect(error.localizedDescription.contains("X-Mock-Session-ID"))
        #expect(mock.requests.isEmpty)
    }

    @Test("A handler that throws CancellationError fails the request rather than leaving it waiting")
    func handlerCancellationErrorFailsPromptly() async throws {
        let mock = IsolatedMockURLProtocol.makeSession { _ in throw CancellationError() }
        defer { IsolatedMockURLProtocol.removeSession(mock.session) }
        var request = URLRequest(url: Self.url)
        // Fails well before this if the error is delivered; a hang would hit it.
        request.timeoutInterval = 5

        let start = Date()
        await #expect(throws: (any Error).self) {
            try await mock.session.data(for: request)
        }
        #expect(Date().timeIntervalSince(start) < 2)
    }
}

struct HTTPBodyDataTests {
    private static let body = Data("body".utf8)

    @Test("Returns httpBody when it is set")
    func returnsHTTPBody() {
        var request = URLRequest(url: URL(string: "https://www.example.com")!)
        request.httpBody = Self.body
        #expect(request.httpBodyData() == Self.body)
    }

    @Test("Reads httpBodyStream when httpBody is not set")
    func readsStream() {
        var request = URLRequest(url: URL(string: "https://www.example.com")!)
        request.httpBodyStream = InputStream(data: Self.body)
        #expect(request.httpBodyData() == Self.body)
    }

    @Test("Returns nil when the request has no body")
    func noBody() {
        #expect(URLRequest(url: URL(string: "https://www.example.com")!).httpBodyData() == nil)
    }

    @Test("Returns nil, rather than crashing, when the stream cannot be read")
    func unreadableStream() throws {
        var request = URLRequest(url: URL(string: "https://www.example.com")!)
        request.httpBodyStream = try #require(InputStream(fileAtPath: "/nonexistent/\(UUID().uuidString)"))
        #expect(request.httpBodyData() == nil)
    }
}
