import Foundation

/// User-facing and mappable errors for networking and configuration.
enum AppError: Error, Equatable, LocalizedError, Sendable {
    case invalidHost(String)
    case missingCredentials
    case unauthorized
    case forbidden
    case notFound
    case rateLimited
    case network(String)
    case httpStatus(Int, String?)
    case malformedResponse(String)
    case keychain(String)
    case cancelled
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
        case .cancelled:
            return "Request cancelled."
        case .unknown(let detail):
            return detail
        }
    }

    /// Map URLSession / HTTP outcomes to stable app errors (no secrets in messages).
    static func mapHTTP(statusCode: Int, bodySnippet: String? = nil) -> AppError {
        switch statusCode {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404:
            return .notFound
        case 429:
            return .rateLimited
        default:
            return .httpStatus(statusCode, bodySnippet)
        }
    }

    static func mapURLError(_ error: URLError) -> AppError {
        if error.code == .cancelled {
            return .cancelled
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
