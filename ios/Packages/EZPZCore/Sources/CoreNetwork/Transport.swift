import Foundation

/// One request as it goes on the wire.
public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [(name: String, value: String)]
    public var body: Data?
    /// How long to wait for the answer before giving up, in seconds.
    public var timeout: TimeInterval

    public func header(_ name: String) -> String? {
        headers.last { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// One answer, read whole.
public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// A header by name, whatever its case.
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// What carries a request and brings its answer back: `URLSessionTransport` in the app, a script in tests. A failure to get any
/// answer throws `ApiError.network`, saying whether the request may have reached the server; cancellation throws `CancellationError`.
public protocol Transport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// The transport over `URLSession`. An ephemeral configuration: no cookies, no cache on disk, no credential store, since nothing the
/// server answers a signed-in call with belongs anywhere but in memory (its responses are `Cache-Control: private`).
public final class URLSessionTransport: Transport {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = URLSessionTransport.configuration()) {
        session = URLSession(configuration: configuration)
    }

    public static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        return configuration
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var url = URLRequest(url: request.url, timeoutInterval: request.timeout)
        url.httpMethod = request.method
        for header in request.headers { url.setValue(header.value, forHTTPHeaderField: header.name) }
        url.httpBody = request.body
        do {
            let (data, response) = try await session.data(for: url)
            guard let http = response as? HTTPURLResponse else {
                throw ApiError.network("The server's answer was not HTTP.", requestMayHaveBeenSent: true)
            }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name] = value }
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw Self.classify(error)
        }
    }

    /// Whether the server could have seen the request that failed. A failure before it was sent (no route, no DNS, a refused
    /// connection, a failed handshake) cannot have changed anything there; one after it (a reset, a lost connection) might have.
    /// URLSession's timeout runs from the last data, so it cannot tell a connection never made from an answer that stopped: a
    /// timeout counts as sent, the side that repeats a request rather than drops it.
    public static func classify(_ error: URLError) -> ApiError {
        let notSent: Set<URLError.Code> = [
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed,
            .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
            .appTransportSecurityRequiresSecureConnection, .internationalRoamingOff, .dataNotAllowed, .callIsActive, .badURL,
            .unsupportedURL,
        ]
        return ApiError.network(
            error.localizedDescription.isEmpty ? "The server could not be reached." : error.localizedDescription,
            requestMayHaveBeenSent: !notSent.contains(error.code))
    }
}
