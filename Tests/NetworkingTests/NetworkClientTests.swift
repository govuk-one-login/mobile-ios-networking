import Foundation
import MockNetworking
@testable import Networking
import Testing

struct NetworkClientTests {
    let configuration: URLSessionConfiguration
    let sut: NetworkClient

    let authorizationProvider: MockAuthorizationProvider
    let clientAttestationProvider: MockClientAttestationProvider
    let dPoPProvider: MockDPoPProvider

    init() {
        configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [MockURLProtocol.self]

        authorizationProvider = MockAuthorizationProvider()
        clientAttestationProvider = MockClientAttestationProvider()
        dPoPProvider = MockDPoPProvider()

        var sut = NetworkClient(configuration: configuration)
        sut.authorizationProvider = authorizationProvider
        sut.clientAttestationProvider = clientAttestationProvider
        sut.dPoPProvider = dPoPProvider

        self.sut = sut
    }
}

extension NetworkClientTests {
    @Test
    func tlsVersion() {
        #expect(configuration.tlsMinimumSupportedProtocolVersion == .TLSv12)
    }

    @Test
    func initialisation_UsesProtocolCachePolicy() {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [MockURLProtocol.self]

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
        let originalDate = Date()
        let firstData = Data("{ testResult \(originalDate)}".utf8)

        MockURLProtocol.handler = {
            (firstData, HTTPURLResponse(statusCode: 200))
        }

        let firstResponse = try await sut.request(.example).execute()
        #expect(firstResponse == firstData)

        let secondData = Data("{ testResult \(Date())}".utf8)

        MockURLProtocol.handler = {
            (secondData, HTTPURLResponse(statusCode: 200))
        }

        let secondResponse = try await sut.request(.example).execute()
        #expect(secondResponse == secondData)
    }

    @Test
    func makeRequest_returnsServerError() async throws {
        MockURLProtocol.handler = {
            (Data(), HTTPURLResponse(statusCode: 404))
        }

        do {
            _ = try await sut.request(.example).execute()
        } catch {
            #expect(error is ServerError)
            #expect((error as? ServerError)?.errorCode == 404)
        }
    }

    @Test
    func makeAuthorizedRequest_attachesAuthorizationToken() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        MockURLProtocol.handler = {
            (data, HTTPURLResponse(statusCode: 200))
        }
        // WHEN I make an authorized request
        let returnedData = try await sut.request(.example).withAuthentication(scope: "testScope").execute()
        #expect(returnedData == data)
        // THEN the correct scope is requested
        #expect(await authorizationProvider.fetchedTokenScope == "testScope")
        // AND the access token is attached
        let request = try #require(MockURLProtocol.requests.first)
        let bearerToken = request.value(forHTTPHeaderField: "Authorization")
        #expect(bearerToken == "Bearer testBearerToken")
        let userAgent = request.allHTTPHeaderFields?["User-Agent"]
        #expect(userAgent == UserAgent().description)
    }

    @Test
    func makeAttestationRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        MockURLProtocol.handler = {
            (data, HTTPURLResponse(statusCode: 200))
        }
        // WHEN I make an attestation request
        let returnedData = try await sut.request(.example).withClientAttestation().execute()
        #expect(returnedData == data)
        // THEN the attestation headers are attached
        let request = try #require(MockURLProtocol.requests.first)
        let clientHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation")
        #expect(clientHeader == "12345")
        let popHeader = request.value(forHTTPHeaderField: "Test-Client-Attestation-PoP")
        #expect(popHeader == "12345")

        let userAgent = request.allHTTPHeaderFields?["User-Agent"]
        #expect(userAgent == UserAgent().description)
    }

    @Test
    func makeDPoPRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        MockURLProtocol.handler = {
            (data, HTTPURLResponse(statusCode: 200))
        }
        // WHEN I make a dPoP request
        let returnedData = try await sut.request(.example).withDPoP().execute()
        #expect(returnedData == data)
        // THEN the dPoP headers are attached
        let request = try #require(MockURLProtocol.requests.first)
        let dPoPHeader = request.value(forHTTPHeaderField: "Test-DPoP")
        #expect(dPoPHeader == "12345")

        let userAgent = request.allHTTPHeaderFields?["User-Agent"]
        #expect(userAgent == UserAgent().description)
    }

    @Test
    func makeAuthAndAttestationRequest() async throws {
        // GIVEN I can connect to the backend server
        let data = Data("{ testResult }".utf8)
        MockURLProtocol.handler = {
            (data, HTTPURLResponse(statusCode: 200))
        }
        // WHEN I make a request with multiple headers
        let returnedData = try await sut.request(.example).withAuthentication(scope: "testScope").withClientAttestation().withDPoP().execute()
        #expect(returnedData == data)
        // THEN all the headers are attached
        let request = try #require(MockURLProtocol.requests.first)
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
