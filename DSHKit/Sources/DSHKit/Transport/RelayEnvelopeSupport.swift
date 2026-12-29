import Foundation

/// Minimal in-memory cookie jar for a single `DSHRelaySession`.
struct DSHRelayCookieJar: Sendable {
    private var values: [String: String] = [:]

    mutating func set(name: String, value: String) {
        values[name] = value
    }

    func header() -> String? {
        guard !values.isEmpty else { return nil }
        return values.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    func hasAuthCookie() -> Bool {
        values.keys.contains { $0.hasPrefix("dsh-auth") }
    }

    func deviceToken() -> String? {
        values["dsh-pocket-device"] ?? values["dsh-acp-device"]
    }

    mutating func clearAuthCookies() {
        values = values.filter { !$0.key.hasPrefix("dsh-auth") }
    }

    mutating func clearAll() {
        values.removeAll()
    }

    mutating func absorbSetCookies(_ rawValues: [String]) {
        for raw in rawValues {
            guard let firstPart = raw.split(separator: ";", maxSplits: 1).first,
                  let eqIdx = firstPart.firstIndex(of: "=") else { continue }
            let name = firstPart[..<eqIdx].trimmingCharacters(in: .whitespaces)
            let value = firstPart[firstPart.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { values[name] = value }
        }
    }
}

/// Pure decoding helpers for `pob-relay` control text frames and E2EE envelopes.
enum DSHRelayEnvelopeSupport {
    static func parseHostPeerState(from text: String) -> (online: Bool, count: Int)? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["t"] as? String == "peer_state",
              (json["role"] as? String) == "host" else {
            return nil
        }
        let online = (json["online"] as? Bool) ?? false
        let count = (json["count"] as? Int) ?? (online ? 1 : 0)
        return (online, count)
    }

    static func decodeHTTPResponse(
        json: [String: Any],
        canonicalAddress: String,
        cookies: inout DSHRelayCookieJar
    ) -> Result<(Data, HTTPURLResponse), Error> {
        let status = (json["status"] as? Int) ?? 502
        var headers = (json["headers"] as? [String: String]) ?? [:]
        if let setCookies = json["set_cookies"] as? [String], !setCookies.isEmpty {
            cookies.absorbSetCookies(setCookies)
            headers["Set-Cookie"] = setCookies.joined(separator: ", ")
        }
        var bodyData = (json["body_b64"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
        if (json["body_enc"] as? String)?.lowercased() == "gzip" {
            do {
                bodyData = try DSHRelayGzip.decompress(bodyData)
            } catch {
                return .failure(DSHError.invalidPayload)
            }
        }
        guard let syntheticURL = URL(string: "\(canonicalAddress)/"),
              let http = HTTPURLResponse(url: syntheticURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return .failure(DSHError.invalidPayload)
        }
        return .success((bodyData, http))
    }

    static func decodeWSItem(_ item: [String: Any]) -> Data {
        let kind = (item["kind"] as? String) ?? "text"
        let payloadStr = (item["data"] as? String) ?? ""
        if kind == "bin", let bin = Data(base64Encoded: payloadStr) { return bin }
        return Data(payloadStr.utf8)
    }

    static func makeHTTPEnvelope(
        id: String,
        method: String,
        path: String,
        headers: [String: String],
        cookie: String?,
        body: Data?
    ) -> [String: Any] {
        var merged = headers
        if let cookie, merged["Cookie"] == nil && merged["cookie"] == nil { merged["Cookie"] = cookie }
        var envelope: [String: Any] = [
            "t": "http_req", "id": id, "method": method.uppercased(),
            "path": path.hasPrefix("/") ? path : "/\(path)", "headers": merged, "accept_enc": ["gzip"],
        ]
        if let body, !body.isEmpty { envelope["body_b64"] = body.base64EncodedString() }
        return envelope
    }

    static func makeWSOpenEnvelope(id: String, path: String, headers: [String: String], cookie: String?) -> [String: Any] {
        var merged = headers
        if let cookie, merged["Cookie"] == nil && merged["cookie"] == nil { merged["Cookie"] = cookie }
        return ["t": "ws_open", "id": id, "path": path.hasPrefix("/") ? path : "/\(path)", "headers": merged, "batch": true]
    }
}
