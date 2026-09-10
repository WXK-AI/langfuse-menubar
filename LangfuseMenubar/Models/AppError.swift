import Foundation

/// User-facing and mappable errors for networking and configuration.
enum AppError: Error, Equatable, LocalizedError, Sendable {
    case invalidHost(String)
    case missingCredentials
    case unauthorized
    case forbidden
    case notFound
    /// HTTP 429. `retryAfter` is when automatic refresh may resume (from Retry-After or a default).
    case rateLimited(retryAfter: Date?)
    /// Device appears offline / no usable network path.
    case offline
    case network(String)
    case httpStatus(Int, String?)
    case malformedResponse(String)
    case keychain(String)
    case launchAtLogin(String)
    case cancelled
    case invalidInput(String)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost(let detail):
            return "Invalid host URL: \(detail)"
        case .missingCredentials:
            return "Add your Langfuse public and secret keys in Settings."
        case .unauthorized:
            return "Authentication failed. Check your public and secret keys."
        case .forbidden:
            return "Access denied. Your keys may lack permission for this project."
        case .notFound:
            return "API endpoint not found. Check the host URL and Langfuse version."
        case .rateLimited:
            return "Rate limited by Langfuse. Try again in a moment."
        case .offline:
            return "You appear to be offline."
        case .network(let detail):
            return "Network error: \(detail)"
        case .httpStatus(let code, let body):
            if let body, !body.isEmpty {
                return "Server returned HTTP \(code)."
            }
            return "Server returned HTTP \(code)."
        case .malformedResponse(let detail):
            return "Unexpected response from Langfuse: \(detail)"
        case .keychain(let detail):
            return "Keychain error: \(detail)"
        case .launchAtLogin(let detail):
            return "Could not update Launch at Login: \(detail)"
        case .cancelled:
            return "Request cancelled."
        case .invalidInput(let detail):
            return detail
        case .unknown(let detail):
            return detail
        }
    }

    /// URLError codes that indicate no usable network (airplane mode, link down, offline DNS).
    static func isOfflineLikeURLErrorCode(_ code: URLError.Code) -> Bool {
        switch code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .cannotFindHost,
             .dnsLookupFailed,
             .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// True when this error should surface as ConnectionStatus.offline.
    var isOfflineLike: Bool {
        switch self {
        case .offline:
            return true
        default:
            return false
        }
    }

    /// Authoritative resume time carried by a rate-limit error, if any.
    var rateLimitedResume: Date? {
        if case .rateLimited(let retryAfter) = self {
            return retryAfter
        }
        return nil
    }

    /// Map URLSession / HTTP outcomes to stable app errors (no secrets in messages).
    static func mapHTTP(statusCode: Int, bodySnippet: String? = nil, retryAfter: Date? = nil) -> AppError {
        switch statusCode {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404:
            return .notFound
        case 429:
            return .rateLimited(retryAfter: retryAfter)
        default:
            return .httpStatus(statusCode, bodySnippet)
        }
    }

    static func mapURLError(_ error: URLError) -> AppError {
        if error.code == .cancelled {
            return .cancelled
        }
        if isOfflineLikeURLErrorCode(error.code) {
            return .offline
        }
        return .network(error.localizedDescription)
    }

    static func map(_ error: Error) -> AppError {
        if let app = error as? AppError {
            return app
        }
        if let urlError = error as? URLError {
            return mapURLError(urlError)
        }
        if error is DecodingError {
            return .malformedResponse("Could not decode metrics payload.")
        }
        if error is CancellationError {
            return .cancelled
        }
        return .unknown(error.localizedDescription)
    }
}

// MARK: - Retry-After parsing

enum RetryAfterParser {
    /// Default automatic pause when 429 has no usable Retry-After header.
    static let defaultPause: TimeInterval = 15 * 60

    /// Parse a Retry-After header value (delta-seconds or HTTP-date) into an absolute resume time.
    /// Returns nil when the header is missing or unparseable.
    static func resumeDate(from headerValue: String?, now: Date = Date()) -> Date? {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        // Delta-seconds (integer)
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }

        // HTTP-date (IMF-fix1123)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        if let date = formatter.date(from: raw) {
            return date
        }

        // Alternate common form without day name
        formatter.dateFormat = "dd MMM yyyy HH':'mm':'ss zzz"
        if let date = formatter.date(from: raw) {
            return date
        }

        return nil
    }

    /// Effective resume time: parsed header, else `now + defaultPause`.
    static func effectiveResumeAt(headerValue: String?, now: Date = Date()) -> Date {
        resumeDate(from: headerValue, now: now) ?? now.addingTimeInterval(defaultPause)
    }
}
