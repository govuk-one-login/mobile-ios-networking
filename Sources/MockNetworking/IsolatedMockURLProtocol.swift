import Foundation

/// A `URLProtocol` that mocks responses for one `URLSession` at a time, so tests that use it can
/// run in parallel.
///
/// Each mock session has a handler of its own, and its requests go only to that handler.
/// ``withSession(simulatedDelay:cacheStoragePolicy:handler:isolation:body:)`` creates one and
/// removes it when `body` returns or throws:
///
/// ```swift
/// try await IsolatedMockURLProtocol.withSession(handler: { request in
///     (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
///                                       httpVersion: nil, headerFields: nil)!)
/// }) { mock in
///     let (data, _) = try await mock.session.data(from: url)
///     #expect(mock.requests.count == 1)
/// }
/// ```
///
/// Where a scope does not fit, for example a session created in a test suite's `init`, use
/// ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)`` and call
/// ``removeSession(_:)-(MockSession)`` yourself.
///
/// To test `NetworkClient`, use ``NetworkClientWithMock`` instead, which sets this up for you.
///
/// ## How requests are routed
///
/// The session's configuration carries a private routing header in `httpAdditionalHeaders`, and
/// each request is matched to its handler by that header. The header is removed before the
/// handler sees the request or it is recorded.
///
/// Code under test that builds its own session from this configuration must keep the header:
/// add to `httpAdditionalHeaders` rather than replacing them. `NetworkClient` does this. A
/// request that has lost the header fails with `URLError(.unsupportedURL)` and a message naming
/// the cause. So does a request that sets the header itself, so it cannot reach another
/// session's handler. Neither reaches the real network.
///
/// `data:` and `file:` URLs are left to URLSession, which loads them locally. Every other request
/// on a mock session goes to the handler.
///
/// ## Things to know
///
/// - If you use ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``, call
///   ``removeSession(_:)-(MockSession)`` when the test ends. Until then the handler stays
///   registered and ``MockSession/requestStream`` does not finish, so `for await` over it does not
///   end.
/// - A request's body is always in `httpBody`, and `httpBodyStream` is `nil`, both for the
///   handler and in ``MockSession/requests``. URLSession hands a `URLProtocol` the body as a
///   stream, so the mock reads it once, before the request is recorded or handled. Each then has
///   its own copy, and reading one does not empty the other. If the stream cannot be read, the
///   request fails with the stream's error, and is not recorded. The body is read whole, and
///   synchronously on URLSession's protocol thread, so a stream that is still being written to
///   on that thread blocks it.
/// - Every request reaches the handler. URLSession never answers a request through a custom
///   `URLProtocol` from its cache, even when an earlier response was stored. To test that a
///   response is stored, see `cacheStoragePolicy` on
///   ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``.
/// - Redirects are not followed. A 3xx response from the handler is delivered to the caller as
///   the final response.
public nonisolated final class IsolatedMockURLProtocol: URLProtocol, @unchecked Sendable {
    public typealias Handler = @Sendable (URLRequest) async throws -> (data: Data, response: URLResponse)

    /// A mock session, and the requests made through it.
    public struct MockSession: Sendable {
        /// A session whose requests all go to the handler.
        ///
        /// To test a type that builds its own session, pass it `session.configuration`.
        public let session: URLSession

        /// Yields each request as it starts, in the same order as ``requests``.
        ///
        /// Use it to wait for a request that the code under test starts without awaiting. It
        /// finishes when ``IsolatedMockURLProtocol/removeSession(_:)-(MockSession)`` is called, and not before,
        /// so a `for await` loop over it does not end until then. Iterate it from one task only.
        public let requestStream: AsyncStream<URLRequest>

        fileprivate let log: RequestLog

        /// Every request made through this session so far, in the order they started, with the
        /// routing header removed.
        ///
        /// Each read returns a snapshot and changes nothing, so it can be read any number of
        /// times, including after ``IsolatedMockURLProtocol/removeSession(_:)-(MockSession)``.
        public var requests: [URLRequest] { log.requests }
    }

    /// Records the requests of one mock session, for both ``MockSession/requests`` and
    /// ``MockSession/requestStream``.
    fileprivate final class RequestLog: @unchecked Sendable {
        // `recorded` is only read and written while holding `lock`.
        private let lock = NSLock()
        private var recorded: [URLRequest] = []
        private let continuation: AsyncStream<URLRequest>.Continuation

        init(continuation: AsyncStream<URLRequest>.Continuation) {
            self.continuation = continuation
        }

        var requests: [URLRequest] { lock.withLock { recorded } }

        /// Appends and yields under the same lock, so the list and the stream see requests in the
        /// same order even when several start at once.
        func record(_ request: URLRequest) {
            lock.withLock {
                recorded.append(request)
                continuation.yield(request)
            }
        }

        func finish() {
            continuation.finish()
        }
    }

    private struct SessionContext: Sendable {
        let handler: Handler
        let delay: TimeInterval
        let cacheStoragePolicy: URLCache.StoragePolicy
        let log: RequestLog
    }

    private static let headerKey = "X-Mock-Session-ID"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [String: SessionContext] = [:]

    // Client-thread state. URLSession calls `startLoading()` and `stopLoading()` on one thread,
    // the client thread, and every client callback is sent back to it, so these are only read and
    // written there. That is what makes the `@unchecked Sendable` conformance sound.
    private var loadingTask: Task<Void, Never>?
    private var isStopped = false

    // MARK: - Factory for Parallel Tests

    /// Runs `body` with a mock session whose requests are all answered by `handler`, then removes
    /// the session.
    ///
    /// The session is removed when `body` returns or throws, as by ``removeSession(_:)-(MockSession)``.
    /// A request that starts after that, for example from a task `body` started without waiting
    /// for it, fails with `URLError(.unsupportedURL)`. Don't keep the session, or a configuration
    /// taken from it, for use after `body` returns.
    ///
    /// - Parameters:
    ///   - simulatedDelay: As for ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``.
    ///   - cacheStoragePolicy: As for ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``.
    ///   - handler: As for ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``.
    ///   - isolation: The actor `body` runs on. Leave it out to use the caller's.
    ///   - body: The test. It receives the session and the requests made through it.
    /// - Returns: Whatever `body` returns.
    public static func withSession<Value>(
        simulatedDelay: TimeInterval = .zero,
        cacheStoragePolicy: URLCache.StoragePolicy = .notAllowed,
        handler: @escaping Handler,
        isolation: isolated (any Actor)? = #isolation,
        body: (MockSession) async throws -> Value
    ) async rethrows -> Value {
        let mock = makeSession(
            simulatedDelay: simulatedDelay,
            cacheStoragePolicy: cacheStoragePolicy,
            handler: handler
        )
        defer { removeSession(mock) }
        return try await body(mock)
    }

    /// Creates a session whose requests are all answered by `handler`.
    ///
    /// Call ``removeSession(_:)-(MockSession)`` when you have finished with it, or use
    /// ``withSession(simulatedDelay:cacheStoragePolicy:handler:isolation:body:)``, which does so
    /// for you.
    ///
    /// The session uses an `ephemeral` configuration with only this protocol installed. To test
    /// a type that builds its own session, pass it `mock.session.configuration`.
    ///
    /// - Parameters:
    ///   - simulatedDelay: How long to wait, in seconds, before calling `handler`. Defaults to
    ///     no delay. Zero, a negative value or NaN means no delay. `.infinity`, or a delay too long
    ///     to represent in nanoseconds, waits until the request is cancelled, which simulates a
    ///     server that never answers.
    ///   - cacheStoragePolicy: Whether URLSession may store responses in the configuration's
    ///     `URLCache`. Defaults to `.notAllowed`. This only controls storage: later requests are
    ///     still sent to `handler`, never answered from the cache. Each mock session's
    ///     configuration has its own in-memory `URLCache`, so stored responses stay within this
    ///     mock session, unless the code under test sets a different `urlCache`, such as
    ///     `URLCache.shared`, which parallel tests would share. URLSession does not store a
    ///     response whose body is empty.
    ///   - handler: Called for each request, with the routing header removed and the body, if any,
    ///     in `httpBody`. Return the data and response to deliver, or throw to fail the request. URLSession rebuilds the error from
    ///     its domain, code and `userInfo`, so the caller cannot catch it by its Swift type: throw
    ///     a `URLError` (for example `URLError(.cancelled)` to simulate cancellation) for the
    ///     caller to catch as one.
    /// - Returns: The session, with the requests made through it.
    public static func makeSession(
        simulatedDelay: TimeInterval = .zero,
        cacheStoragePolicy: URLCache.StoragePolicy = .notAllowed,
        handler: @escaping Handler
    ) -> MockSession {
        let id = UUID().uuidString
        let (stream, continuation) = AsyncStream.makeStream(of: URLRequest.self)
        let log = RequestLog(continuation: continuation)

        let context = SessionContext(
            handler: handler,
            delay: simulatedDelay,
            cacheStoragePolicy: cacheStoragePolicy,
            log: log
        )

        lock.withLock {
            sessions[id] = context
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IsolatedMockURLProtocol.self]
        config.httpAdditionalHeaders = [headerKey: id]

        return MockSession(session: URLSession(configuration: config), requestStream: stream, log: log)
    }

    /// Unregisters the handler for `mock` and finishes its ``MockSession/requestStream``.
    ///
    /// Requests that start after this fail with `URLError(.unsupportedURL)` and a message saying
    /// the session is not registered. Requests already in flight finish normally.
    /// ``MockSession/requests`` can still be read. The session is not invalidated. Removing a
    /// session that has already been removed does nothing.
    ///
    /// - Parameter mock: The mock session from
    ///   ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)``.
    public static func removeSession(_ mock: MockSession) {
        removeSession(mock.session)
    }

    /// Unregisters the handler for `session` and finishes its ``MockSession/requestStream``.
    ///
    /// The same as ``removeSession(_:)-(MockSession)``, for when you have only the session, or
    /// another session built from its configuration. Passing a session that
    /// ``makeSession(simulatedDelay:cacheStoragePolicy:handler:)`` did not create does nothing.
    ///
    /// - Parameter session: A mock session's `session`, or any session built from its
    ///   configuration.
    public static func removeSession(_ session: URLSession) {
        guard let id = session.configuration.httpAdditionalHeaders?[headerKey] as? String else { return }
        let context = lock.withLock { sessions.removeValue(forKey: id) }
        context?.log.finish()
    }

    // MARK: - URLProtocol Lifecycle

    public override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    /// Claims every request except `data:` and `file:` URLs, so a request on a mock session never
    /// reaches the real network.
    ///
    /// This class is only installed on mock sessions, so every request it sees comes from one.
    /// Returning `false` for a request without the routing header would hand it to URLSession's
    /// built-in HTTP stack, and the request would go to the real server. That happens when code
    /// under test replaces `httpAdditionalHeaders` rather than adding to them. `startLoading()`
    /// fails such requests with `URLError(.unsupportedURL)` and a message that explains the
    /// cause. `data:` and `file:` URLs are left to URLSession, which loads them without the
    /// network.
    public override static func canInit(with request: URLRequest) -> Bool {
        switch request.url?.scheme?.lowercased() {
        case "data", "file":
            false
        default:
            true
        }
    }

    public override func startLoading() {
        var cleanRequest = self.request
        guard let id = cleanRequest.value(forHTTPHeaderField: Self.headerKey) else {
            client?.urlProtocol(self, didFailWithError: Self.routingError(for: cleanRequest, reason: """
                it has no "\(Self.headerKey)" header. Did the code under test replace the \
                configuration's httpAdditionalHeaders instead of adding to them?
                """))
            return
        }
        // `originalRequest` is the request as the caller made it, without the session's
        // `httpAdditionalHeaders`. A routing header there was set by the caller, and a header set
        // on a request takes precedence over the session's, so it would route this request to
        // whichever session it names.
        if task?.originalRequest?.value(forHTTPHeaderField: Self.headerKey) != nil {
            client?.urlProtocol(self, didFailWithError: Self.routingError(for: cleanRequest, reason: """
                it sets the "\(Self.headerKey)" header itself. That header is reserved for routing \
                requests to their own mock session.
                """))
            return
        }
        guard let context = Self.lock.withLock({ Self.sessions[id] }) else {
            client?.urlProtocol(self, didFailWithError: Self.routingError(for: cleanRequest, reason: """
                its mock session is not registered. Either removeSession(_:) has already been \
                called for it, or the session was not created by makeSession.
                """))
            return
        }

        // Remove the routing header before the request is recorded or handled.
        cleanRequest.setValue(nil, forHTTPHeaderField: Self.headerKey)

        // URLSession hands a protocol the body only as a stream, and copies of a request share
        // that one stream, so whichever of the recorded request and the handler read it first
        // would leave the other an empty body. Read it once, here, into `httpBody`, which is a
        // value. Setting `httpBody` also sets `httpBodyStream` to `nil`.
        if let bodyStream = cleanRequest.httpBodyStream {
            do {
                cleanRequest.httpBody = try bodyStream.readToEnd()
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
        }

        context.log.record(cleanRequest)

        let requestToHandle = cleanRequest
        let clientThread = ClientThread.current()

        // This task captures `self`, which relies on the class's `@unchecked Sendable`. A checked
        // `Sendable` conformance on another `URLProtocol` subclass in this module has been seen to
        // make whole-module (Release) builds reject this capture: see `MockURLProtocol`.
        loadingTask = Task {
            do {
                if let nanoseconds = context.delay.sleepNanoseconds {
                    try await Task.sleep(nanoseconds: nanoseconds)
                }
                try Task.checkCancellation()

                let result = try await context.handler(requestToHandle)

                onClientThread(clientThread) { protocolInstance, client in
                    client.urlProtocol(
                        protocolInstance,
                        didReceive: result.response,
                        cacheStoragePolicy: context.cacheStoragePolicy
                    )
                    client.urlProtocol(protocolInstance, didLoad: result.data)
                    client.urlProtocolDidFinishLoading(protocolInstance)
                }
            } catch {
                // Only `stopLoading()` cancels this task, and `onClientThread` already drops
                // callbacks after it. Check the task's state rather than the error's type: a
                // handler can throw `CancellationError` itself, and that must still fail the
                // request rather than leave it waiting until it times out.
                guard !Task.isCancelled else { return }
                onClientThread(clientThread) { protocolInstance, client in
                    client.urlProtocol(protocolInstance, didFailWithError: error)
                }
            }
        }
    }

    public override func stopLoading() {
        isStopped = true
        loadingTask?.cancel()
        loadingTask = nil
    }

    // MARK: - Client Thread

    /// The thread that called `startLoading()`, and the run loop modes to reach it in.
    ///
    /// `Thread` is not marked `Sendable`, but the only thing done with it off the client thread is
    /// `perform(_:on:with:waitUntilDone:modes:)`, which is made to be called from any thread.
    private struct ClientThread: @unchecked Sendable {
        let thread: Thread
        let modes: [String]

        /// Must be called from `startLoading()`, on the client thread.
        static func current() -> ClientThread {
            // As in Apple's CustomHTTPProtocol sample: use the mode the run loop is in now, and
            // the default mode too in case it is only running in that one later.
            let currentMode = RunLoop.current.currentMode ?? .default
            var modes = [currentMode.rawValue]
            if currentMode != .default {
                modes.append(RunLoop.Mode.default.rawValue)
            }
            return ClientThread(thread: .current, modes: modes)
        }
    }

    /// A client callback, boxed as an object so it can go through `perform(_:on:with:...)`.
    private final class ClientCallback: NSObject, Sendable {
        let body: @Sendable (IsolatedMockURLProtocol, any URLProtocolClient) -> Void

        init(_ body: @escaping @Sendable (IsolatedMockURLProtocol, any URLProtocolClient) -> Void) {
            self.body = body
        }
    }

    /// Runs `body` with the client on the client thread, unless `stopLoading()` has run first.
    ///
    /// URLProtocol requires every call to the client to be made on the thread that called
    /// `startLoading()`, and none to be made after `stopLoading()`. Running the check and the
    /// calls on that thread, where `stopLoading()` also runs, means the two cannot interleave.
    private func onClientThread(
        _ clientThread: ClientThread,
        _ body: @escaping @Sendable (IsolatedMockURLProtocol, any URLProtocolClient) -> Void
    ) {
        perform(
            #selector(runClientCallback(_:)),
            on: clientThread.thread,
            with: ClientCallback(body),
            waitUntilDone: false,
            modes: clientThread.modes
        )
    }

    @objc private func runClientCallback(_ callback: ClientCallback) {
        guard !isStopped, let client else { return }
        callback.body(self, client)
    }
}

extension IsolatedMockURLProtocol {
    /// The error for a request that cannot be routed to a mock session's handler.
    ///
    /// URLSession turns any error a protocol reports into a `URLError` that keeps only the code
    /// and the `userInfo`, so the explanation goes in `NSLocalizedDescriptionKey`. The code is
    /// `.unsupportedURL`, the one URLSession uses when no protocol can handle a request.
    ///
    /// - Parameters:
    ///   - request: The request that could not be routed.
    ///   - reason: Why, worded to follow "cannot be routed to a mock session because".
    fileprivate static func routingError(for request: URLRequest, reason: String) -> URLError {
        let message = """
            IsolatedMockURLProtocol: the request to \(request.url?.absoluteString ?? "<no URL>") \
            cannot be routed to a mock session because \(reason)
            """
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: message]
        if let url = request.url {
            userInfo[NSURLErrorFailingURLErrorKey] = url
        }
        return URLError(.unsupportedURL, userInfo: userInfo)
    }
}

fileprivate extension TimeInterval {
    /// This delay in nanoseconds, for `Task.sleep(nanoseconds:)`.
    ///
    /// `nil` for no delay: zero, negative or NaN (for which `> 0` is false). `UInt64.max`, which
    /// sleeps until cancelled, for infinity or any delay too long for `UInt64`, which converting
    /// would trap on.
    var sleepNanoseconds: UInt64? {
        guard self > 0 else { return nil }
        let nanoseconds = self * 1_000_000_000
        // `Double(UInt64.max)` rounds up to 2^64, and every `Double` below it fits in `UInt64`.
        return nanoseconds < Double(UInt64.max) ? UInt64(nanoseconds) : .max
    }
}
