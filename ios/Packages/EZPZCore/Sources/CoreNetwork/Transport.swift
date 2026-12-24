import Foundation
import Synchronization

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

    /// Brings an answer's body to `file`, never held whole: a mission overlay may be a gigabyte. Only a 2xx is written there; any other
    /// answer's body comes back in the response. `progress` is told how much has come, from 0 to 1, where the server said how much there is.
    func download(_ request: HTTPRequest, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> HTTPResponse
}

extension Transport {
    public func download(_ request: HTTPRequest, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> HTTPResponse
    {
        var answer = try await send(request)
        if (200..<300).contains(answer.status) {
            try answer.body.write(to: file, options: .atomic)
            answer.body = Data()
        }
        progress(1)
        return answer
    }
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

    private static func wire(_ request: HTTPRequest) -> URLRequest {
        var url = URLRequest(url: request.url, timeoutInterval: request.timeout)
        url.httpMethod = request.method
        for header in request.headers { url.setValue(header.value, forHTTPHeaderField: header.name) }
        url.httpBody = request.body
        return url
    }

    private static func answer(_ response: URLResponse, _ body: Data) throws -> HTTPResponse {
        guard let http = response as? HTTPURLResponse else {
            throw ApiError.network("The server's answer was not HTTP.", requestMayHaveBeenSent: true)
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: body)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.data(for: Self.wire(request))
            return try Self.answer(response, data)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw Self.classify(error)
        }
    }

    /// Watches one download's progress: URLSession's async download tells its delegate only of the task.
    private final class Watch: NSObject, URLSessionTaskDelegate, Sendable {
        let told: @Sendable (Double) -> Void
        private let seen = Mutex<NSKeyValueObservation?>(nil)

        init(_ told: @escaping @Sendable (Double) -> Void) { self.told = told }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let observation = task.progress.observe(\.fractionCompleted) { [told] progress, _ in told(progress.fractionCompleted) }
            seen.withLock { $0 = observation }
        }
    }

    public func download(_ request: HTTPRequest, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> HTTPResponse
    {
        do {
            let (made, response) = try await session.download(for: Self.wire(request), delegate: Watch(progress))
            defer { try? FileManager.default.removeItem(at: made) }
            let answer = try Self.answer(response, Data())
            guard (200..<300).contains(answer.status) else {
                return try Self.answer(response, (try? Data(contentsOf: made)) ?? Data())
            }
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: made, to: file)
            return answer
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
