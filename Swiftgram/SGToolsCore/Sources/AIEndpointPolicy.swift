import Foundation

/// Validate a user-selected HTTPS endpoint before attaching an API key.
/// Built-in providers have fixed origins; custom endpoints are explicit.
public enum AIEndpointPolicy {
    public static func accepts(baseURL: String, requiredBaseURL: String?) -> Bool {
        guard baseURL.utf8.count <= 2048,
              let parts = URLComponents(string: baseURL),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443,
              !parts.percentEncodedPath.contains("%"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.url != nil else { return false }
        if let requiredBaseURL {
            let normalized = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            return normalized == requiredBaseURL
        }
        return true
    }

    public static func acceptsModelPath(_ model: String) -> Bool {
        !model.isEmpty && model.utf8.count <= 128 && model.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
        } && model != "." && model != ".."
    }
}
