import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct APIProblem: Decodable, Sendable, Equatable {
    public let id: String?
    public let code: String
    public let title: String?
    public let detail: String?
}

public enum AppStoreError: Error, Sendable, Equatable {
    case invalidInput
    case invalidToken
    case invalidResponse
    case invalidPagination
    case http(status: Int, problems: [APIProblem], retryAfter: String?)
    case appNotFound
    case ambiguousApp
    case versionNotFound
    case ambiguousVersion
}

struct Page<Item: Decodable>: Decodable {
    struct Links: Decodable { let next: String? }
    let data: [Item]
    let links: Links?
    let included: [BuildResource]?
}

private struct Failure: Decodable { let errors: [APIProblem] }

/// An App Store Connect client. The provider supplies a raw, unexpired App Store Connect JWT per request.
public struct AppStoreClient: Sendable {
    public typealias TokenProvider = @Sendable () async throws -> String
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void
    private let token: TokenProvider
    private let signer: AppStoreTokenProvider?
    private let transport: Transport
    private let retryPolicy: AppStoreRetryPolicy
    private let sleep: Sleep
    private let quota = RateLimitState()

    public var latestRateLimit: AppStoreRateLimit? {
        get async { await quota.latest }
    }

    public init(tokenProvider: @escaping TokenProvider, retryPolicy: AppStoreRetryPolicy = .standard) {
        self.init(tokenProvider: tokenProvider, retryPolicy: retryPolicy) { request in
            try await ConveyTransport.send(request)
        }
    }

    public init(tokenProvider: AppStoreTokenProvider, retryPolicy: AppStoreRetryPolicy = .standard) {
        self.init(tokenProvider: tokenProvider, retryPolicy: retryPolicy) { request in
            try await ConveyTransport.send(request)
        }
    }

    init(tokenProvider: AppStoreTokenProvider, retryPolicy: AppStoreRetryPolicy = .standard,
         transport: @escaping Transport) {
        self.init(tokenProvider: { try await tokenProvider.token() }, retryPolicy: retryPolicy,
                  signer: tokenProvider, transport: transport)
    }

    init(tokenProvider: @escaping TokenProvider, retryPolicy: AppStoreRetryPolicy = .standard,
         signer: AppStoreTokenProvider? = nil,
         sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
         transport: @escaping Transport) {
        token = tokenProvider
        self.signer = signer
        self.transport = transport
        self.retryPolicy = retryPolicy
        self.sleep = sleep
    }

    func pages<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = []) async throws -> [Page<T>] {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.appstoreconnect.apple.com"
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        guard var url = parts.url else { throw AppStoreError.invalidInput }

        var visited = Set<URL>()
        var result = [Page<T>]()
        let decoder = JSONDecoder()
        while true {
            try Task.checkCancellation()
            guard visited.insert(url).inserted else { throw AppStoreError.invalidPagination }
            let data = try await send(url: url)
            let page = try decoder.decode(Page<T>.self, from: data)
            result.append(page)
            guard let next = page.links?.next else { return result }
            url = try Self.nextURL(next, after: url)
        }
    }

    static func nextURL(_ next: String, after url: URL) throws -> URL {
        guard let target = URLComponents(string: next), target.scheme == "https",
              target.host == "api.appstoreconnect.apple.com", target.port == nil, target.user == nil, target.password == nil,
              target.percentEncodedPath == URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath, target.fragment == nil,
              let nextURL = target.url else { throw AppStoreError.invalidPagination }
        return nextURL
    }

    func send(url: URL, method: String = "GET", body: Data? = nil, accept: String = "application/json") async throws -> Data {
        let read = method == "GET"
        var retries = 0
        var refreshed = false
        var delay: TimeInterval = 0
        while true {
            try Task.checkCancellation()
            let cooldown = await quota.remainingDelay()
            if cooldown > 0, !read || retryPolicy.maxRetries == 0 || cooldown > retryPolicy.maximumDelay {
                throw AppStoreError.http(status: 429, problems: [], retryAfter: String(format: "%.0f", ceil(cooldown)))
            }
            if max(delay, cooldown) > 0 {
                try await sleep(max(delay, cooldown))
                try Task.checkCancellation()
            }
            delay = 0
            let jwt = try await token()
            guard !jwt.isEmpty, jwt.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw AppStoreError.invalidToken
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer " + jwt, forHTTPHeaderField: "Authorization")
            request.httpMethod = method
            request.httpBody = body
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            request.setValue(accept, forHTTPHeaderField: "Accept")
            let canRetry = read && retries < retryPolicy.maxRetries
            let data: Data
            let response: HTTPURLResponse
            try Task.checkCancellation()
            do {
                (data, response) = try await transport(request)
            } catch let error as URLError where canRetry && AppStoreRetryPolicy.isTransient(error) {
                delay = retryPolicy.backoff(retries)
                retries += 1
                continue
            }

            let status = response.statusCode
            let header = response.value(forHTTPHeaderField: "Retry-After")
            let wait = AppStoreRetryPolicy.retryAfter(header)
            await quota.record(response.value(forHTTPHeaderField: "X-Rate-Limit"),
                               cooldown: status == 429 ? wait : nil)
            if (200..<300).contains(status) { return data }
            if status == 401, let signer {
                await signer.invalidate(jwt)
                if canRetry, !refreshed {
                    refreshed = true
                    retries += 1
                    continue
                }
            }
            if canRetry, [408, 429, 500, 502, 503, 504].contains(status),
               (wait ?? 0) <= retryPolicy.maximumDelay {
                delay = wait ?? retryPolicy.backoff(retries)
                retries += 1
                continue
            }
            let problems = try? JSONDecoder().decode(Failure.self, from: data)
            throw AppStoreError.http(status: status, problems: problems?.errors ?? [], retryAfter: header)
        }
    }
}
