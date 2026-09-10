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
    /// Snapshot for the current query, or nil before the first load.
    var snapshot: InsightsPreviewSnapshot? { get }

    /// Loads the snapshot for `query`. Implementations must ignore stale
    /// completions: a slower earlier request must not replace a later one.
    func load(query: InsightsPreviewQuery) async

    /// User-initiated refresh. Backend enforces eligibility (e.g. rate-limit
    /// resume times); the UI simply reflects the result.
    func refresh() async

    /// True while any load/refresh is in flight.
    var isLoading: Bool { get }
}
