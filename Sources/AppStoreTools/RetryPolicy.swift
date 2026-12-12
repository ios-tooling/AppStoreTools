import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Automatic retries are limited to reads. Mutation and upload errors go directly to the caller.
public struct AppStoreRetryPolicy: Sendable {
    public static let standard = Self(maxRetries: 2)
    public static let disabled = Self(maxRetries: 0)

    public let maxRetries: Int
    public let maximumDelay: TimeInterval

    /// Retry at most ten times. A server delay beyond the bound fails promptly instead of retrying early.
    public init(maxRetries: Int, maximumDelay: TimeInterval = 30) {
        self.maxRetries = min(10, max(0, maxRetries))
        self.maximumDelay = maximumDelay.isFinite ? min(3600, max(0, maximumDelay)) : 0
    }

    func backoff(_ attempt: Int) -> TimeInterval {
        let delay = min(maximumDelay, 0.5 * pow(2.0, Double(attempt)))
        return Double.random(in: (delay / 2)...delay)
    }

    static func retryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            return TimeInterval(value) ?? .infinity
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    static func isTransient(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
            return true
        default: return false
        }
    }
}

/// Most recent rolling-hour quota reported by Apple on this client.
public struct AppStoreRateLimit: Equatable, Sendable {
    public let hourlyLimit: Int
    public let remaining: Int

    init?(_ header: String) {
        var values: [String: Int] = [:]
        for item in header.split(separator: ";") {
            let parts = item.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            values[parts[0].trimmingCharacters(in: .whitespaces)] = Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        guard let limit = values["user-hour-lim"], let left = values["user-hour-rem"],
              limit >= 0, left >= 0 else { return nil }
        hourlyLimit = limit
        remaining = left
    }
}

/// Client copies and independent paginated reads share the same server-imposed cooldown.
actor RateLimitState {
    private(set) var latest: AppStoreRateLimit?
    private var deadline: TimeInterval = 0

    func record(_ header: String?, cooldown: TimeInterval?) {
        if let header, let quota = AppStoreRateLimit(header) { latest = quota }
        if let cooldown, cooldown.isFinite, cooldown > 0 {
            deadline = max(deadline, ProcessInfo.processInfo.systemUptime + cooldown)
        }
    }

    func remainingDelay() -> TimeInterval {
        max(0, deadline - ProcessInfo.processInfo.systemUptime)
    }
}
