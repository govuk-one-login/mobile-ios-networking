import Foundation

/// MockURLProtocol
///
/// Used for mocking a url response for unit testing.
///
/// Every session that uses this class shares one `handler` and one `requests` list, so tests
/// that use it cannot run in parallel. Use ``NetworkClientWithMock`` to test `NetworkClient`, or
/// ``IsolatedMockURLProtocol`` for other code, instead. Both give each session its own handler and
/// requests.
@available(*, deprecated, message: """
    Shares one handler and request list between all tests, so it is not safe for parallel tests. \
    Use NetworkClientWithMock.withClient or IsolatedMockURLProtocol.withSession instead.
    """)
// `@unchecked` because `URLProtocol` has mutable state of its own. A checked `Sendable` here also
// makes a whole-module (Release) build reject `IsolatedMockURLProtocol`'s loading task, which
// captures `self`.
public final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    enum MockURLProtocolError: String, Error {
        case noHandlerSet = "⚠️ Remember to set a handler closure when using MockURLProtocol"
    }

    private static let queue = DispatchQueue(label: "MockURLProtocol-static-queue")
    nonisolated(unsafe) private static var _requests: [URLRequest] = []
    nonisolated(unsafe) private static var _handler: (@Sendable () throws -> (data: Data, response: URLResponse)) = defaultHandler

    public static var requests: [URLRequest] { queue.sync { _requests } }
    public static var handler: @Sendable () throws -> (data: Data, response: URLResponse) {
        get { queue.sync { _handler} }
        set { queue.sync { _handler = newValue} }
    }

    static let defaultHandler: (@Sendable () throws -> (Data, URLResponse)) = {
        assertionFailure(MockURLProtocolError.noHandlerSet.rawValue)
        throw MockURLProtocolError.noHandlerSet
    }
    
    public static func clear() {
        queue.sync {
            _requests = []
            _handler = defaultHandler
        }
    }
    
    public override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }
    
    public override static func canInit(with request: URLRequest) -> Bool {
        queue.sync { _requests.append(request) }
        return true
    }
    
    public override func startLoading() {
        do {
            let handlerResult = try Self.handler()
            
            client?.urlProtocol(self, didReceive: handlerResult.response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: handlerResult.data)
            client?.urlProtocolDidFinishLoading(self)
            
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    
    public override func stopLoading() {
        // This method is unused in the mock currently
    }
}
