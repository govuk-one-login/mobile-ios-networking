import Foundation
import MockNetworking
// Deliberately not `@testable`: these tests use only what a consuming team can see.
import Networking
import Testing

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
    func removingTwiceIsHarmless() async throws {
        let mock = Self.makeSession()
        let other = Self.makeSession()
        defer { IsolatedMockURLProtocol.removeSession(other) }
        _ = try await mock.session.data(from: Self.url)

        IsolatedMockURLProtocol.removeSession(mock)
        IsolatedMockURLProtocol.removeSession(mock)

        // What was recorded is kept, and other sessions still work.
        #expect(mock.requests.count == 1)
        _ = try await other.session.data(from: Self.url)
        #expect(other.requests.count == 1)
    }

    @Test("withSession returns what body returns, and removes the session afterwards")
    func withSessionRemovesOnReturn() async throws {
        var escaped: IsolatedMockURLProtocol.MockSession?
        let value = await IsolatedMockURLProtocol.withSession(handler: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }) { mock in
            escaped = mock
            return 42
        }

        #expect(value == 42)
        try await Self.expectNotRegistered(try #require(escaped))
    }

    @Test("withSession removes the session, and rethrows, when body throws")
    func withSessionRemovesOnThrow() async throws {
        struct BodyError: Error {}
        var escaped: IsolatedMockURLProtocol.MockSession?

        await #expect(throws: BodyError.self) {
            try await IsolatedMockURLProtocol.withSession(handler: { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }) { mock in
                escaped = mock
                throw BodyError()
            }
        }

        try await Self.expectNotRegistered(try #require(escaped))
    }

    @Test("A request that sets the routing header itself fails, rather than reaching another session's handler")
    func spoofedRoutingHeaderFails() async throws {
        let target = Self.makeSession()
        let sender = Self.makeSession()
        defer {
            IsolatedMockURLProtocol.removeSession(target)
            IsolatedMockURLProtocol.removeSession(sender)
        }
        let targetID = try #require(
            target.session.configuration.httpAdditionalHeaders?["X-Mock-Session-ID"] as? String
        )
        var request = URLRequest(url: Self.url)
        request.setValue(targetID, forHTTPHeaderField: "X-Mock-Session-ID")

        let error = try await #require(throws: URLError.self) {
            try await sender.session.data(for: request)
        }

        #expect(error.code == .unsupportedURL)
        #expect(error.localizedDescription.contains("sets the \"X-Mock-Session-ID\" header itself"))
        #expect(target.requests.isEmpty)
        #expect(sender.requests.isEmpty)
    }

    @Test("A data: URL is loaded by URLSession, not sent to the handler")
    func dataURLIsNotHandled() async throws {
        let handled = Flag()
        let mock = IsolatedMockURLProtocol.makeSession { request in
            await handled.set()
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock) }

        let (data, _) = try await mock.session.data(from: try #require(URL(string: "data:text/plain,hello")))

        #expect(data == Data("hello".utf8))
        #expect(await handled.value == false)
        #expect(mock.requests.isEmpty)
    }

    @Test("A redirect from the handler is delivered as the final response, not followed")
    func redirectIsNotFollowed() async throws {
        let mock = IsolatedMockURLProtocol.makeSession { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
                                     headerFields: ["Location": "https://www.example.com/elsewhere"])!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock) }

        let (_, response) = try await mock.session.data(from: Self.url)

        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(mock.requests.map(\.url) == [Self.url])
    }

    @Test("simulatedDelay waits before calling the handler")
    func simulatedDelayWaits() async throws {
        let mock = IsolatedMockURLProtocol.makeSession(simulatedDelay: 0.2) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock) }

        let start = Date()
        _ = try await mock.session.data(from: Self.url)

        #expect(Date().timeIntervalSince(start) >= 0.2)
    }

    @Test("A negative or NaN simulatedDelay means no delay", arguments: [-1, TimeInterval.nan])
    func nonPositiveDelayIsNoDelay(delay: TimeInterval) async throws {
        let mock = IsolatedMockURLProtocol.makeSession(simulatedDelay: delay) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock) }

        let start = Date()
        _ = try await mock.session.data(from: Self.url)

        #expect(Date().timeIntervalSince(start) < 1)
    }

    @Test("An infinite or huge simulatedDelay waits until the caller cancels, without crashing",
          arguments: [TimeInterval.infinity, 1e300])
    func unboundedDelayWaitsForCancellation(delay: TimeInterval) async throws {
        try await Self.expectCancellationStopsHandler(simulatedDelay: delay)
    }

    @Test("Cancelling a request during the delay fails it with .cancelled, and the handler is not called")
    func callerCancellation() async throws {
        try await Self.expectCancellationStopsHandler(simulatedDelay: 10)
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

    /// Expects a request on `mock` to fail because the session has been removed.
    private static func expectNotRegistered(_ mock: IsolatedMockURLProtocol.MockSession) async throws {
        let error = try await #require(throws: URLError.self) {
            try await mock.session.data(from: Self.url)
        }
        #expect(error.code == .unsupportedURL)
        #expect(error.localizedDescription.contains("is not registered"))
    }

    /// Starts a request on a session with `simulatedDelay`, cancels it during the delay, and
    /// expects it to fail promptly with `.cancelled` without the handler being called.
    private static func expectCancellationStopsHandler(simulatedDelay: TimeInterval) async throws {
        let handled = Flag()
        let mock = IsolatedMockURLProtocol.makeSession(simulatedDelay: simulatedDelay) { request in
            await handled.set()
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        defer { IsolatedMockURLProtocol.removeSession(mock) }

        let start = Date()
        let request = Task { try await mock.session.data(from: Self.url) }
        try await Task.sleep(nanoseconds: 100_000_000)
        request.cancel()

        let error = try await #require(throws: URLError.self) { try await request.value }
        #expect(error.code == .cancelled)
        #expect(Date().timeIntervalSince(start) < 2)
        // Give a wrongly delivered handler call time to happen before checking.
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await handled.value == false)
    }
}

/// Records whether something happened, from any task.
private actor Flag {
    private(set) var value = false
    func set() { value = true }
}
