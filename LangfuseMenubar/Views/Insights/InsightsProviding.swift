import Foundation

/// Mockable backend seam for the Insights window.
///
/// The view model owns filters/interaction; the provider owns aggregation,
/// capability checks, eligibility, and freshness (see DATA_CONTRACT.md).
/// GLM 5.3's production provider will publish `InsightsSnapshot` through this
/// same surface; until then the UI binds to the temporary preview DTOs under
/// `PreviewSupport/`, which decode the contract fixtures exactly.
@MainActor
protocol InsightsProviding: AnyObject {
    /// Snapshot for the current query, or nil before the first load / when the
    /// last load failed with no prior data.
    var snapshot: InsightsPreviewSnapshot? { get }

    /// True while any load/refresh is in flight.
    var isLoading: Bool { get }

    /// The most recent load/refresh failure, if any. Surfaces fixture decode
    /// errors in demo mode and query/transport failures in production, so the
    /// UI can show an explicit error state instead of silent empty data.
    var lastError: InsightsProviderError? { get }

    /// Loads the snapshot for `query`. Implementations must ignore stale
    /// completions: a slower earlier request must not replace a later one.
    func load(query: InsightsPreviewQuery) async

    /// User-initiated refresh. Backend enforces eligibility (e.g. rate-limit
    /// resume times); the UI simply reflects the result.
    func refresh() async
}

/// A user-presentable provider failure with a recovery hint.
enum InsightsProviderError: Error, Equatable {
    /// The loaded payload could not be decoded / validated against contract v1.
    case decodeFailed(String)
    /// A requested fixture resource is missing from the bundle.
    case fixtureMissing(String)
    /// A production query failed (network, aggregation, capability).
    case queryFailed(String)
    /// The payload's major schema version is unsupported.
    case unsupportedSchemaVersion(Int)

    var localizedDescription: String {
        switch self {
        case .decodeFailed(let detail):
            return "Could not read the usage data: \(detail)"
        case .fixtureMissing(let name):
            return "Demo fixture \"\(name)\" is missing."
        case .queryFailed(let detail):
            return "The usage query failed: \(detail)"
        case .unsupportedSchemaVersion(let version):
            return "Unsupported data version (\(version)). The app and backend need a compatible contract."
        }
    }
}
