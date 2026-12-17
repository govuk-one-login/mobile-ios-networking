import Foundation
// Deliberately not `@testable`: these tests use only what a consuming team can see.
import MockNetworking
import Testing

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
    func unreadableStream() {
        var request = URLRequest(url: URL(string: "https://www.example.com")!)
        request.httpBodyStream = InputStream(fileAtPath: "/nonexistent/\(UUID().uuidString)")
        #expect(request.httpBodyData() == nil)
    }

    @Test("A second read of the same stream returns nil")
    func secondStreamReadIsNil() {
        var request = URLRequest(url: URL(string: "https://www.example.com")!)
        request.httpBodyStream = InputStream(data: Self.body)
        #expect(request.httpBodyData() == Self.body)
        #expect(request.httpBodyData() == nil)
    }
}
