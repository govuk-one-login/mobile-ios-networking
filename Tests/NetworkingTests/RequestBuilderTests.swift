import Foundation
@testable import Networking
import Testing

struct RequestBuilderTests {
    // NetworkClient Mock
    actor MockNetworkClient: NetworkClientProtocol {
        var receivedRequest: NetworkRequest?

        func makeRequest(_ request: NetworkRequest) async throws -> Data {
            receivedRequest = request
            return Data()
        }
    }

    let sut: RequestBuilder
    let mockNetworkClient: MockNetworkClient

    init() {
        mockNetworkClient = MockNetworkClient()
        sut = RequestBuilder(client: mockNetworkClient, request: URLRequest.example)
    }
}

extension RequestBuilderTests {
    @Test
    func authentication_request() async {
        // No auth scope set by default
        #expect(await sut.request.authScope == nil)

        // Make sure request has an authscope
        let newSut = await sut.withAuthentication(scope: "test_auth_scope")
        #expect(await newSut.request.authScope == "test_auth_scope")
    }

    @Test
    func attestation_request() async {
        // No auth scope set by default
        #expect(await sut.request.requiresClientAttestation == false)

        // Make sure request has an authscope
        let newSut = await sut.withClientAttestation()
        #expect(await newSut.request.requiresClientAttestation)
        #expect(await newSut.request.requiresDPoP == false)
    }

    @Test
    func dPoP_request() async {
        // No auth scope set by default
        #expect(await sut.request.requiresDPoP == false)

        // Make sure request has an authscope
        let newSut = await sut.withDPoP()
        #expect(await newSut.request.requiresDPoP)
        #expect(await newSut.request.requiresClientAttestation == false)
    }

    @Test
    func execute_request() async throws {
        let data = try await sut.execute()

        #expect(data == Data())
        // Make sure execute calls makeRequest on the NetworkClient its invoked
        #expect(await mockNetworkClient.receivedRequest?.urlRequest == URLRequest.example)
    }

    @Test
    func example_call() async {
        #expect(await sut.request.requiresClientAttestation == false)
        #expect(await sut.request.requiresDPoP == false)
        #expect(await sut.request.authScope == nil)

        let requestBuilder = await sut
            .withAuthentication(scope: "testAuth")
            .withClientAttestation()
            .withDPoP()

        // Make sure request has all the set parameters
        #expect(await requestBuilder.request.requiresClientAttestation)
        #expect(await requestBuilder.request.requiresDPoP)
        #expect(await requestBuilder.request.authScope == "testAuth")
    }
}
