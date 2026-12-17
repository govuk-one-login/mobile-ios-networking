import Foundation

// Types and helpers that `IsolatedMockURLProtocol` uses internally. They are in their own file
// only to keep `IsolatedMockURLProtocol.swift` within SwiftLint's file length limit; none of
// them is public.

extension IsolatedMockURLProtocol {
    /// Records the requests of one mock session, for both ``MockSession/requests`` and
    /// ``MockSession/requestStream``.
    final class RequestLog: @unchecked Sendable {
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

    /// The thread that called `startLoading()`, and the run loop modes to reach it in.
    ///
    /// `Thread` is not marked `Sendable`, but the only thing done with it off the client thread is
    /// `perform(_:on:with:waitUntilDone:modes:)`, which is made to be called from any thread.
    struct ClientThread: @unchecked Sendable {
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
    final class ClientCallback: NSObject, Sendable {
        let body: @Sendable (IsolatedMockURLProtocol, any URLProtocolClient) -> Void

        init(_ body: @escaping @Sendable (IsolatedMockURLProtocol, any URLProtocolClient) -> Void) {
            self.body = body
        }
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
    static func routingError(for request: URLRequest, reason: String) -> URLError {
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

extension TimeInterval {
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
