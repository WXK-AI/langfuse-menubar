import Foundation

enum HostURLNormalizer {
    /// Trim, ensure https scheme when missing, strip trailing slashes, harden scheme/host/path.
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

        // Reject embedded credentials, query, and fragment.
        if components.user != nil || components.password != nil {
            throw AppError.invalidHost("URL must not contain user credentials.")
        }
        if let query = components.query, !query.isEmpty {
            throw AppError.invalidHost("URL must not contain a query string.")
        }
        if let fragment = components.fragment, !fragment.isEmpty {
            throw AppError.invalidHost("URL must not contain a fragment.")
        }
        // Clear any empty residual query/fragment markers.
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil

        // Path: trim trailing slashes; reject ".." segments.
        if let path = components.path.nilIfEmpty {
            var cleaned = path
            while cleaned.hasSuffix("/") {
                cleaned.removeLast()
            }
            let segments = cleaned.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if segments.contains("..") {
                throw AppError.invalidHost("Path must not contain '..' segments.")
            }
            components.path = cleaned
        } else {
            components.path = ""
        }

        guard let hostName = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hostName.isEmpty else {
            throw AppError.invalidHost("Missing host name.")
        }

        // Require https unless loopback (dev self-host).
        let loopback = isLoopbackHost(hostName)
        if scheme == "http" && !loopback {
            throw AppError.invalidHost("HTTPS is required except for localhost / loopback.")
        }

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

    /// `{host}/api/public/v2/metrics` with safe path join (preserves base path).
    static func metricsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "v2", "metrics"])
    }

    /// Legacy `{host}/api/public/metrics` used by self-hosted Langfuse v3.
    static func legacyMetricsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "metrics"])
    }

    /// `{host}/api/public/v2/observations` with safe path join (preserves base path).
    static func observationsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "v2", "observations"])
    }

    /// Legacy `{host}/api/public/observations` used by self-hosted Langfuse v3.
    static func legacyObservationsURL(host: URL) -> URL {
        safeAppend(host: host, pathComponents: ["api", "public", "observations"])
    }

    /// Append path components via `URLComponents` (not string concatenation).
    static func safeAppend(host: URL, pathComponents: [String]) -> URL {
        guard var components = URLComponents(url: host, resolvingAgainstBaseURL: false) else {
            return host.appending(pathComponents: pathComponents)
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        for raw in pathComponents {
            let part = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !part.isEmpty else { continue }
            if part == ".." {
                // Defensive: never allow traversal via append.
                continue
            }
            path += "/" + part
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        if let url = components.url {
            return url
        }
        return host.appending(pathComponents: pathComponents)
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]" {
            return true
        }
        return false
    }
}

private extension URL {
    func appending(pathComponents: [String]) -> URL {
        pathComponents.reduce(self) { partial, component in
            let cleaned = component.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleaned.isEmpty else { return partial }
            return partial.appendingPathComponent(cleaned)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
