import Foundation

/// Pure retry, jittered backoff, `Retry-After` parsing, and control-frame policy for `pob-relay` v1.
/// Keeps `DSHRelaySession` focused on socket multiplexing and strictly under the architecture line cap.
public enum DSHRelayRetryPolicy {
    /// Relaxed keepalive interval matching Cloudflare's `$0` edge `WebSocketRequestResponsePair("ping", "pong")`.
    public static let defaultKeepaliveInterval: Duration = .seconds(60)
    /// Exponential backoff steps: 5s -> 15s -> 45s -> 2m -> 5m -> 10m cap.
    public static let reconnectStepsSeconds: [TimeInterval] = [5, 15, 45, 120, 300, 600]
    /// Safe floor for HTTP `Retry-After` and quota/rate-limit cooldowns.
    public static let minRetryAfterSeconds: TimeInterval = 30
    /// Safe ceiling for HTTP `Retry-After` (15 minutes).
    public static let maxRetryAfterSeconds: TimeInterval = 900
    /// Multiplicative random jitter (±20%) to break synchronized reconnect herds.
    public static let jitterRatio: Double = 0.2
    /// `pob-relay` close codes.
    public static let closeCodeHostReplaced = 4001
    public static let closeCodeLimitExceeded = 4429
    public static let hostReplacedMinDelaySeconds: TimeInterval = 60

    /// Returns true for plain-text edge auto-response frames that must be ignored silently.
    public static func shouldIgnoreControlText(_ text: String) -> Bool {
        text == "pong"
    }

    /// Parses an HTTP `Retry-After` value (delay-seconds or HTTP-date), clamped to `30s...900s`.
    public static func parseRetryAfter(_ raw: String?, now: Date = Date()) -> TimeInterval? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let seconds: TimeInterval
        if let numeric = TimeInterval(trimmed), numeric.isFinite {
            seconds = numeric
        } else if let date = parseHTTPDate(trimmed) {
            seconds = date.timeIntervalSince(now)
        } else {
            return nil
        }
        guard seconds.isFinite, seconds > 0 else { return nil }
        return min(maxRetryAfterSeconds, max(minRetryAfterSeconds, ceil(seconds)))
    }

    /// Extracts `Retry-After` (or a `30s` floor on 429/500/503) from a failed WebSocket upgrade response.
    public static func extractRetryAfter(from response: HTTPURLResponse?, now: Date = Date()) -> TimeInterval? {
        guard let response else { return nil }
        if let header = headerValue(in: response, name: "Retry-After"),
           let parsed = parseRetryAfter(header, now: now) {
            return parsed
        }
        if response.statusCode == 429 || response.statusCode == 500 || response.statusCode == 503 {
            return minRetryAfterSeconds
        }
        return nil
    }

    /// Builds edge-only `/health` URL (never `?deep=1`, so querying it costs 0 DO requests).
    public static func healthCheckURL(forRelayURL relayURL: String) -> URL? {
        guard let normalized = DSHRelayURL.normalizedBase(relayURL),
              var components = URLComponents(string: normalized) else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "wss": components.scheme = "https"
        case "ws": components.scheme = "http"
        default: return nil
        }
        components.path = "/health"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Parses quota backoff from `pob-relay` edge `/health` (including HTTP 200 `{ degraded: true, error: "relay_quota_exceeded" }`).
    public static func parseHealthQuotaRetryAfter(
        data: Data,
        response: HTTPURLResponse?,
        now: Date = Date()
    ) -> TimeInterval? {
        if let header = headerValue(in: response, name: "Retry-After"),
           let parsed = parseRetryAfter(header, now: now) {
            return parsed
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let errorCode = json["error"] as? String
            let degraded = (json["degraded"] as? Bool) ?? false
            if errorCode == "relay_quota_exceeded" || degraded {
                if let num = json["retry_after"] as? NSNumber {
                    return parseRetryAfter(num.stringValue, now: now) ?? minRetryAfterSeconds
                }
                if let str = json["retry_after"] as? String {
                    return parseRetryAfter(str, now: now) ?? minRetryAfterSeconds
                }
                return minRetryAfterSeconds
            }
        }
        if let status = response?.statusCode, status == 429 || status == 500 || status == 503 {
            return minRetryAfterSeconds
        }
        return nil
    }

    /// Computes jittered exponential backoff (`5s -> 15s -> 45s -> 2m -> 5m -> 10m` cap).
    /// Honors `retryAfter` (clamped `30s...900s`) and close-code floors (`4429`, `4001`).
    public static func nextReconnectDelay(
        attempt: Int,
        retryAfter: TimeInterval? = nil,
        closeCode: Int? = nil,
        randomUnit: Double = Double.random(in: 0...1)
    ) -> TimeInterval {
        let safeAttempt = max(0, attempt)
        let idx = min(safeAttempt, reconnectStepsSeconds.count - 1)
        let base = reconnectStepsSeconds[idx]
        let unit = randomUnit.isFinite ? min(1.0, max(0.0, randomUnit)) : 0.5
        let jitterFactor = 1.0 + ((unit * 2.0) - 1.0) * jitterRatio
        let cap = reconnectStepsSeconds[reconnectStepsSeconds.count - 1]
        var delay = min(cap, max(1.0, (base * jitterFactor).rounded()))

        if closeCode == closeCodeLimitExceeded {
            delay = max(delay, minRetryAfterSeconds)
        } else if closeCode == closeCodeHostReplaced {
            delay = max(delay, hostReplacedMinDelaySeconds)
        }

        if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
            let clamped = min(maxRetryAfterSeconds, max(minRetryAfterSeconds, ceil(retryAfter)))
            delay = min(maxRetryAfterSeconds, max(delay, clamped))
        }
        return delay
    }

    /// Returns true if an error description indicates server quota exhaustion or 429/5xx/1101.
    public static func errorIndicatesBackoffFloor(_ message: String) -> Bool {
        let lower = message.lowercased()
        if lower.contains("relay_quota_exceeded") { return true }
        return lower.range(of: #"\b(429|500|503|1101)\b"#, options: .regularExpression) != nil
    }

    private static func headerValue(in response: HTTPURLResponse?, name: String) -> String? {
        guard let response else { return nil }
        if let exact = response.value(forHTTPHeaderField: name), !exact.isEmpty {
            return exact
        }
        let target = name.lowercased()
        for (k, v) in response.allHeaderFields {
            if let key = k as? String, key.lowercased() == target {
                return "\(v)"
            }
        }
        return nil
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

/// Bridges `URLSessionWebSocketTask` open/close delegate callbacks so `DSHRelaySession`
/// only resets backoff after an actual HTTP 101 WebSocket handshake succeeds.
final class DSHRelaySocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let onOpen: @Sendable (URLSessionWebSocketTask) -> Void
    private let onClose: @Sendable (URLSessionWebSocketTask, Int) -> Void

    init(
        onOpen: @escaping @Sendable (URLSessionWebSocketTask) -> Void,
        onClose: @escaping @Sendable (URLSessionWebSocketTask, Int) -> Void
    ) {
        self.onOpen = onOpen
        self.onClose = onClose
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        onOpen(webSocketTask)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        onClose(webSocketTask, closeCode.rawValue)
    }
}
