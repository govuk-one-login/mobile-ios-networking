import Foundation

extension URLRequest {
    /// The request's body, from `httpBody` if it is set, or else read from `httpBodyStream`.
    ///
    /// Requests recorded by ``IsolatedMockURLProtocol`` and ``NetworkClientWithMock`` always have
    /// their body in `httpBody`, so for them this is the same as `httpBody`.
    ///
    /// Reading `httpBodyStream` uses it up and closes it: a second call on the same request, or
    /// on a copy of it, which shares the stream, returns `nil`.
    ///
    /// - Returns: The body, or `nil` if the request has none or its stream cannot be read.
    public func httpBodyData() -> Data? {
        if let httpBody {
            return httpBody
        }
        guard let httpBodyStream else { return nil }
        return try? httpBodyStream.readToEnd()
    }
}

extension InputStream {
    /// Opens the stream, reads it to the end, and closes it.
    ///
    /// - Throws: The stream's `streamError` if reading fails, or
    ///   `URLError(.requestBodyStreamExhausted)` if it fails without one.
    func readToEnd() throws -> Data {
        open()
        defer { close() }

        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var data = Data()

        while true {
            let count = read(&buffer, maxLength: bufferSize)
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                return data
            } else {
                throw streamError ?? URLError(.requestBodyStreamExhausted)
            }
        }
    }
}
