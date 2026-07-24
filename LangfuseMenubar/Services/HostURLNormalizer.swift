import Foundation

enum HostURLNormalizer {
    /// Trim, ensure https scheme when missing, strip trailing slashes, reject non-http(s).
    static func normalize(_ raw: String) throws -> URL {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.invalidHost("Host is empty.")
        }

        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }

        guard var components = URLComponents(string: trimmed) else {
            throw AppError.invalidHost("Could not parse URL.")
        }

        guard let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw AppError.invalidHost("Only http and https are supported.")
        }
        components.scheme = scheme

        // Drop path trailing slashes / empty path noise; keep host only as base.
        if let path = components.path.nilIfEmpty {
            var cleaned = path
            while cleaned.hasSuffix("/") {
                cleaned.removeLast()
            }
            components.path = cleaned
        } else {
            components.path = ""
        }

        // Remove trailing slash from string form edge cases
        guard var url = components.url else {
            throw AppError.invalidHost("Could not build URL.")
        }

        var absolute = url.absoluteString
        while absolute.hasSuffix("/") {
            absolute.removeLast()
        }
        guard let normalized = URL(string: absolute) else {
            throw AppError.invalidHost("Could not normalize URL.")
        }
        url = normalized

        guard url.host != nil, !(url.host ?? "").isEmpty else {
            throw AppError.invalidHost("Missing host name.")
        }

        return url
    }

    /// `{host}/api/public/v2/metrics` with safe path join.
    static func metricsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "v2", "metrics"])
    }

    /// `{host}/api/public/v2/observations` with safe path join.
    static func observationsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "v2", "observations"])
    }

    static func safeAppend(host: URL, pathComponents: [String]) -> URL {
        var base = host.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        let suffix = pathComponents
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        return URL(string: "\(base)/\(suffix)") ?? host.appendingPathComponent(suffix)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
