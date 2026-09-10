import Foundation

// MARK: - Temporary UI-owned contract DTOs (preview/demo seam)
//
// These types decode `docs/insights/fixtures/*.json` exactly as specified by
// `docs/insights/insights-v1.schema.json` (contract v1). They are owned by the
// UI layer until GLM 5.3 delivers production Swift DTOs under
// `Models/Insights/`; at integration this file is deleted and the preview
// provider decodes GLM's `InsightsSnapshot` instead. Names carry the
// `InsightsPreview` prefix so no view can accidentally depend on them as the
// production model.

/// Wire enums mirror the schema exactly (raw values are the contract strings).

enum InsightsPreviewMode: String, Codable, Sendable {
    case live
    case demo
}

enum InsightsPreviewUnit: String, Codable, Sendable {
    case tokens, requests, turns, sessions, days, percent
    case USD, CNY, EUR
}

enum InsightsPreviewBasis: String, Codable, Sendable {
    case reported, observed, estimated
    case observedApiCost, providerBilled, apiEquivalentEstimate
    case unavailable
}

enum InsightsPreviewCoverage: String, Codable, Sendable {
    case complete, partial, unavailable
}

enum InsightsPreviewSourceState: String, Codable, Sendable {
    case connected, collecting, stale, offline, authRequired, unsupported, disconnected
}

enum InsightsPreviewCapability: String, Codable, Sendable {
    case tokenHistory, requestHistory, turnHistory, sessionHistory
    case modelBreakdown, projectBreakdown, quotaWindows, apiCost
}

enum InsightsPreviewOverlapPolicy: String, Codable, Sendable {
    case primary, supplemental, unresolved
}

enum InsightsPreviewQuotaState: String, Codable, Sendable {
    case available, stale, unavailable, rateLimited, authRequired, disconnected
}

enum InsightsPreviewQuotaOrigin: String, Codable, Sendable {
    case push, poll, session, manual
}

enum InsightsPreviewInsightBasis: String, Codable, Sendable {
    case observed, estimated
}

struct InsightsPreviewMeasure: Codable, Equatable, Sendable {
    let value: Double?
    let unit: InsightsPreviewUnit
    let basis: InsightsPreviewBasis
    let coverage: InsightsPreviewCoverage
}

struct InsightsPreviewSource: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let harnessId: String?
    let providerId: String?
    let accountId: String?
    let state: InsightsPreviewSourceState
    let capabilities: [InsightsPreviewCapability]
    let collectionStartDay: String?
    let lastSuccessAt: Date?
    let overlapPolicy: InsightsPreviewOverlapPolicy
    let coverageNote: String?
}

struct InsightsPreviewCard: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let measure: InsightsPreviewMeasure
    let sourceIds: [String]
    let detail: String?
}

struct InsightsPreviewDay: Codable, Equatable, Sendable {
    let day: String
    let value: Double?
    let coverage: InsightsPreviewCoverage
    let sourceIds: [String]
}

struct InsightsPreviewHeatmap: Codable, Equatable, Sendable {
    let metric: String
    let unit: InsightsPreviewUnit
    let timeZone: String
    let days: [InsightsPreviewDay]
}

struct InsightsPreviewTrend: Codable, Equatable, Sendable {
    let metric: String
    let unit: InsightsPreviewUnit
    let days: [InsightsPreviewDay]
}

struct InsightsPreviewBreakdownRow: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let value: Double?
    let sourceIds: [String]
}

struct InsightsPreviewBreakdown: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let metric: String
    let unit: InsightsPreviewUnit
    let coverage: InsightsPreviewCoverage
    let rows: [InsightsPreviewBreakdownRow]
}

struct InsightsPreviewQuotaWindow: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let durationMinutes: Int?
    let usedPercent: Double?
    let resetAt: Date?
}

struct InsightsPreviewQuotaAccount: Codable, Equatable, Identifiable, Sendable {
    let accountId: String
    let providerId: String
    let displayName: String
    let planName: String?
    let bucketScopeId: String
    let sourceId: String
    let state: InsightsPreviewQuotaState
    let origin: InsightsPreviewQuotaOrigin
    let observedAt: Date?
    let staleAfter: Date?
    let windows: [InsightsPreviewQuotaWindow]

    var id: String { bucketScopeId }
}

struct InsightsPreviewInsight: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let basis: InsightsPreviewInsightBasis
    let sourceIds: [String]
}

struct InsightsPreviewQuery: Codable, Equatable, Sendable {
    let startDay: String
    let endDay: String
    let timeZone: String
    let sourceIds: [String]
    let metric: String
}

/// Full snapshot payload; `schemaVersion` must be exactly 1.
struct InsightsPreviewSnapshot: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let mode: InsightsPreviewMode
    let generatedAt: Date
    let query: InsightsPreviewQuery
    let sources: [InsightsPreviewSource]
    let cards: [InsightsPreviewCard]
    let heatmap: InsightsPreviewHeatmap
    let trend: InsightsPreviewTrend
    let breakdowns: [InsightsPreviewBreakdown]
    let quotaAccounts: [InsightsPreviewQuotaAccount]
    let insights: [InsightsPreviewInsight]

    static let supportedSchemaVersion = 1

    /// Decoder matching the contract: ISO-8601 timestamps with fractional
    /// seconds; calendar days stay strings (interpreted in `query.timeZone`).
    static func decode(_ data: Data) throws -> InsightsPreviewSnapshot {
        // Gate the major version before decoding the payload so an
        // incompatible document fails with a negotiable error, not a
        // confusing keyNotFound from a shape we don't understand.
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           probe.schemaVersion != supportedSchemaVersion {
            throw InsightsPreviewError.unsupportedSchemaVersion(probe.schemaVersion)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = InsightsFormatting.parseISO8601(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected ISO-8601 date-time, got \"\(raw)\""
            )
        }
        let snapshot = try decoder.decode(InsightsPreviewSnapshot.self, from: data)
        guard snapshot.schemaVersion == supportedSchemaVersion else {
            throw InsightsPreviewError.unsupportedSchemaVersion(snapshot.schemaVersion)
        }
        return snapshot
    }

    private struct VersionProbe: Decodable {
        let schemaVersion: Int
    }
}

enum InsightsPreviewError: Error, Equatable {
    case unsupportedSchemaVersion(Int)
    case fixtureMissing(String)
}
