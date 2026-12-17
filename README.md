# Networking

Implementation of a Networking client and Mock Networking client module. Also a Token Generation module.

## Installation

To use Networking in a SwiftPM project:

1. Add the following line to the dependencies in your `Package.swift` file:

```swift
.package(url: "https://github.com/govuk-one-login/mobile-ios-networking", from: "5.0.0"),
```

2. Add `Networking` as a dependency for your target:

```swift
.target(name: "MyTarget", dependencies: [
    .product(name: "Networking", package: "mobile-ios-networking")
]),
```

Or for `MockNetworking`:
```swift
.testTarget(name: "MyTestTarget",
            dependencies: [
                "MyTarget",
                .product(name: "MockNetworking", package: "mobile-ios-networking")
            ]
)
```

3. Add `import Networking`, `import MockNetworking` or `import TokenGeneration` in your source code.

## Package description

## Networking

The `Networking` module is a unified implementation for networking to ensure that all HTTP requests made from the app are consistently well-formed and have a user agent attached.

Certificate pinning is not recommended in general for mobile applications, but given the sensitive nature of our applications we pin certificates as an additional layer of protection against man-in-the-middle attacks.

This package does not pin certificates itself. Apps configure pinning through `NSAppTransportSecurity` / `NSPinnedDomains` in their `Info.plist`, and it then applies to every `NetworkClient`. [The Apple Developer documentation](https://developer.apple.com/news/?id=g9ejcf8y) explains how this is set up.

> Within Sources/Networking exist the following protocols and types for enabling the app to make network requests.

### Protocols

`AppBundle` used to extend `Bundle` to provide an abstraction layer to decouple required properties for use in `UserAgent` struct and in mocks.

`Device` used to extend `ProcessInfo` to provide an abstraction layer to decouple required properties for use in `UserAgent` struct and in mocks.

`AuthorizationProvider`, `ClientAttestationProvider` and `DPoPProvider` are implemented by the app to supply an access token, client attestation headers and DPoP headers for requests that need them. See [Providers](#providers).

### Types

#### NetworkClient
`NetworkClient` is an actor that sends network requests. Requests are built with `request(_:)` and sent with `execute()`, see [RequestBuilder](#requestbuilder). It is `Sendable`, so one client can be shared across the app.

Create a client with `NetworkClient()`, which uses a new `URLSessionConfiguration.default`, or with `NetworkClient(urlCache:)`. Both accept optional providers. Responses are cached according to the request's cache policy.

Every client requires TLS 1.2 or later and adds a `User-Agent` header built from `UserAgent.current`. Certificate pinning is not done in this package. Apps configure it through `NSAppTransportSecurity` / `NSPinnedDomains` in their `Info.plist`.

`makeRequest` is called by `execute()` and is not meant to be called directly. Its signature is:

```swift
public func makeRequest(_ request: NetworkRequest) async throws -> Data
```

It throws a `ServerError` for a response with a status code outside 200 to 299.

##### Providers

Requests that need an access token, client attestation or DPoP get them from providers that the app implements:

| Builder method | Provider needed |
|---|---|
| `withAuthentication(scope:)` | `AuthorizationProvider` |
| `withClientAttestation()` | `ClientAttestationProvider` |
| `withDPoP()` | `DPoPProvider` |

Pass providers to the initialiser, or set them later, for example after the user signs in:

```swift
let client = NetworkClient(clientAttestationProvider: attestationProvider)

// Later
await client.set(authorizationProvider: authProvider)

// On sign out
await client.set(authorizationProvider: nil)
```

The `set` methods return the client, so calls can be chained. Because `NetworkClient` is an actor, every part of the app that holds the client sees the change.

- Set a provider before starting any request that needs it. A request without its provider stops at an `assertionFailure` in Debug builds, and throws a `NetworkClientError` in Release builds.
- A request uses the providers that were set when it started. Changing a provider does not affect requests already in progress.

##### Using a custom cache

By default `NetworkClient()` caches responses in `URLCache.shared`, which is shared with all other traffic in the app. To keep a set of responses (for example certificate revocation lists) in a cache you control, pass your own `URLCache`:

```swift
let directory = FileManager.default
    .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("CRLCache")
let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 20_000_000, directory: directory)

let client = NetworkClient(urlCache: cache)
```

Requests use `.useProtocolCachePolicy`, so the server's HTTP caching headers decide whether a stored response is reused or revalidated. Keep a reference to the cache if you need to inspect stored responses without making a request. A disk cache does not store a single response larger than roughly 5% of its `diskCapacity`, so size it well above the largest response you expect.

#### RequestBuilder
`RequestBuilder` is an actor that builds a `NetworkRequest` and sends it through a `NetworkClientProtocol`. It hides the details of how `NetworkRequest` and the client interact.

Get one from `client.request(_:)`, add what the request needs, then call `execute()`:

```swift
let data = try await client.request(urlRequest)
    .withAuthentication(scope: "scope")
    .withClientAttestation()
    .withDPoP()
    .execute()
```

- `withAuthentication(scope:)` adds an `Authorization: Bearer` header with a token for `scope` from the client's `AuthorizationProvider`.
- `withClientAttestation()` adds the headers from the client's `ClientAttestationProvider`.
- `withDPoP()` adds the headers from the client's `DPoPProvider`.

Headers are added when `execute()` runs, not when the builder methods are called. `RequestBuilder(client:request:)` is also public, for clients that implement `NetworkClientProtocol` themselves.

#### UserAgent
`UserAgent` is a struct encapsulating helpful additional information to be included in HTTP headers when making network requests.

This enables us to see in our backend logs with version of the app is making the call, making it easier for us to triage issues and fix bugs.

Conforms to: `CustomStringConvertible`

You can set various details in the UserAgent, line in the below samples. It will also set the app name from `CFBundleName` and the version from `CFBundleShortVersionString`. We pass these through to a `description` element and then use that with the network call. For example, for [GOV.UK ID Check](https://apps.apple.com/gb/app/gov-uk-id-check/id1629050566) 1.18.0 running on [iPhone SE 2](https://gist.github.com/adamawolf/3048717) on iOS 16.5.1, this would show up as `ID_Check/1.18.0 iPhone12,8 iOS/16.5.1 CFNetwork/1408.0.4 Darwin/22.5.0`

```swift
    private var appInfo: String {
        "\(appName)/\(appVersion)"
    }
    
    var description: String {
        "\(appInfo) \(deviceModel) \(osVersion) \(cfNetwork) \(darwin)"
    }
```

#### DarwinVersion
`DarwinVersion` used as part of assembling the `UserAgent` properties. This type gets the `Darwin` version of the current OS from the `utsname` struct.

Conforms to: `CustomStringConvertible`

#### DeviceModel 
`DeviceModel` used as part of assembling the `UserAgent` properties. This type gets the device model from the `utsname` struct.

Conforms to: `CustomStringConvertible`

#### Version 
`Version` used as part of assembling the `UserAgent` properties. It has two initialisers. The one used when creating the `UserAgent` takes a `String` argument and separates it into components for `major`, `minor` and `increment` version numbers which are then stored in constant properties. The other initialiser accepts separate `Int` types directly for `major`, `minor` and `increment`.

Conforms to: `CustomStringConvertible`, `Decodable` and `Comparable`.


### Extensions

Extension on `HTTPURLResponse` adds an `isSuccessful` bool computed property that based on the `statusCode` of the response. For `statusCode` in the range 200 to 299 inclusive it returns `true`, otherwise it returns `false`. This allows querying HTTP response codes directly on the HTTP response for example:

```swift
guard response.isSuccessful else {
// do work if unsuccessful
return
}
// do work if successful
```


## Error Handling

### Protocols
#### ErrorWithCode 
`ErrorWithCode` conforms to `Error` and includes the following requirements:

```swift
var hash: String? { get }
var errorCode: Int { get }
var endpoint: String? { get }
```

``errorCode`` being the HTTP error code from a network request and `endpoint` can be set when initialising the error.

There is a protocol extension on `ErrorWithCode` that returns and stores a hash from the `errorCode` and `endpoint` properties. This hash uses a deterministic hashing algorithm, as such, you can rely on the output hash being the same for consistent input values. This makes the `hash` property useful for error tracking and reporting via logging or analytics.

### Types
#### ServerError 
`ServerError` conforms to `ErrorWithCode`. It includes a constant string property `reason` which is set to `"server"`

There is then an extension on `ServerError` which adds a `parameters` dictionary computed property of type `[String: String]. This includes the `endpoint`, `code` (the `errorcode`), `hash` and `reason` properties. This is for analytics and logging purposes, allowing a single property to be submitted to a remote service if required.



## Example Implementation

### How to use the Network Client

To use the `NetworkClient` first make sure your module or app has a dependency on `Networking` and the file has an import for `Networking`. Then create a `NetworkClient` with the providers your requests need, build a request with `request(_:)` and send it with `execute()`.

```swift
import Networking

struct TokenProvider: AuthorizationProvider {
    let tokenStore: TokenStore // your own type

    func fetchToken(withScope scope: String) async throws -> String {
        try await tokenStore.accessToken(for: scope)
    }
}

...

// Create one client and share it: it is an actor, so it is safe to use from any task.
let client = NetworkClient() // initialised with a new URLSessionConfiguration.default

...

// After the user signs in
await client.set(authorizationProvider: TokenProvider(tokenStore: tokenStore))

...

var request = URLRequest(url: baseURL.appendingPathComponent("someURLPath"))
request.httpMethod = "GET"

do {
    let data = try await client.request(request)
        .withAuthentication(scope: "someScope")
        .execute()
    // decode data
} catch let error as ServerError {
    // the server responded with a status code outside 200 to 299
    // error.errorCode is the status code and error.response the response body
} catch {
    // handle other errors, for example a URLError if the request could not be sent
}
```

How you handle the returned data would depend on what data you expect to be returned.


## TokenGeneration

The `TokenGeneration` module is intended to facilitate the creation of tokens which are commonly used to secure network calls.
The first (and currently only) token type which this module supports is a [JWT (JSON Web Token)](https://datatracker.ietf.org/doc/html/rfc7519).

### JWTGenerator
`JWTGenerator` is a type which takes a `JWTRepresentation` which includes dictionary properties for the header and payload of the JWT and a Signing Service which is used to create the JWT signature.

The format of a JWT is a header, a payload and a signed representation of the header and payload. The header and payload elements of a JWT are JSON objects which are then base64url encoded. The signature is a signed representation of the header and payload, then base64url encoded. These are concatenated, and therefore separated by "."s to create a format suitable for reliable network transit.
