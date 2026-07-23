import Foundation

/// How to present USD amounts from the API. No conversion — amounts stay USD; only the label style changes.
enum CurrencyDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    /// `$1.42` via locale currency formatter (USD).
    case symbol
    /// `USD 1.42` with an explicit currency code prefix.
    case code

    var id: String { rawValue }

    var title: String {
        switch self {
        case .symbol: return "Symbol ($1.42)"
        case .code: return "Code (USD 1.42)"
        }
    }
}
