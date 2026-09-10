import XCTest
@testable import LangfuseMenubar

/// Query-context identity: merges are only permitted within a compatible
/// connection/day context; everything else replaces the snapshot.
final class QueryContextTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func connection(
        id: UUID = UUID(),
        host: String = "https://cloud.langfuse.com",
        publicKey: String = "pk-a"
    ) -> ConnectionConfig {
        ConnectionConfig(id: id, displayName: "Test", hostString: host, publicKey: publicKey)
    }

    func testSameConnectionSameDayIsCompatible() {
        let conn = connection()
        let a = QueryContext(connection: conn, credentialRevision: 1, now: t0)
        let b = QueryContext(connection: conn, credentialRevision: 1, now: t0.addingTimeInterval(3600))
        XCTAssertTrue(a.isCompatible(with: b))
        XCTAssertTrue(a.isSameConnection(as: b))
    }

    func testDifferentPublicKeyIsNotCompatible() {
        let id = UUID()
        let a = QueryContext(connection: connection(id: id, publicKey: "pk-a"), credentialRevision: 1, now: t0)
        let b = QueryContext(connection: connection(id: id, publicKey: "pk-b"), credentialRevision: 2, now: t0)
        XCTAssertFalse(a.isCompatible(with: b))
        XCTAssertFalse(a.isSameConnection(as: b))
    }

    func testDifferentHostIsNotCompatible() {
        let id = UUID()
        let a = QueryContext(connection: connection(id: id, host: "https://cloud.langfuse.com"), credentialRevision: 1, now: t0)
        let b = QueryContext(connection: connection(id: id, host: "https://us.cloud.langfuse.com"), credentialRevision: 2, now: t0)
        XCTAssertFalse(a.isCompatible(with: b))
    }

    func testHostNormalizationMakesEquivalentHostsCompatible() {
        let id = UUID()
        let a = QueryContext(connection: connection(id: id, host: "cloud.langfuse.com/"), credentialRevision: 1, now: t0)
        let b = QueryContext(connection: connection(id: id, host: "https://cloud.langfuse.com"), credentialRevision: 1, now: t0)
        XCTAssertEqual(a.normalizedHost, b.normalizedHost)
        XCTAssertTrue(a.isCompatible(with: b))
    }

    func testCredentialRevisionChangeIsNotCompatible() {
        let conn = connection()
        let a = QueryContext(connection: conn, credentialRevision: 1, now: t0)
        let b = QueryContext(connection: conn, credentialRevision: 2, now: t0)
        XCTAssertFalse(a.isCompatible(with: b))
        XCTAssertFalse(a.isSameConnection(as: b))
    }

    func testDifferentDayIsNotCompatibleButSameConnection() {
        let conn = connection()
        let day1 = QueryContext(connection: conn, credentialRevision: 1, now: t0)
        let nextDay = t0.addingTimeInterval(86_400)
        let day2 = QueryContext(connection: conn, credentialRevision: 1, now: nextDay)
        XCTAssertFalse(day1.isCompatible(with: day2))
        XCTAssertTrue(day1.isSameConnection(as: day2))
    }

    func testDifferentTimezoneIsNotCompatible() {
        let conn = connection()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        var kl = Calendar(identifier: .gregorian)
        kl.timeZone = TimeZone(identifier: "Asia/Kuala_Lumpur")!
        let a = QueryContext(connection: conn, credentialRevision: 1, now: t0, calendar: utc)
        let b = QueryContext(connection: conn, credentialRevision: 1, now: t0, calendar: kl)
        XCTAssertFalse(a.isCompatible(with: b))
    }

    // MARK: - Snapshot merge rules

    func testIncompatibleContextReplacesWholeSnapshot() {
        let id = UUID()
        let connA = connection(id: id, publicKey: "pk-a")
        let connB = connection(id: id, publicKey: "pk-b")
        let contextA = QueryContext(connection: connA, credentialRevision: 1, now: t0)
        let contextB = QueryContext(connection: connB, credentialRevision: 2, now: t0)

        var snapshot = UsageSnapshot.empty
        var resultA = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 42, observationCount: 100, totalsRefreshedAt: t0)
        )
        resultA.record(.success(.totals, attemptedAt: t0))
        resultA.topModels = [ModelCost(name: "gpt-4", cost: 40)]
        resultA.record(.success(.models, attemptedAt: t0))
        snapshot.applyFetchResult(resultA, hostString: contextA.normalizedHost, context: contextA, at: t0)
        XCTAssertEqual(snapshot.todayCost, 42)
        XCTAssertEqual(snapshot.metrics.topModels.count, 1)

        // B's fetch fails totals but "succeeds" with nothing: no A data may survive.
        var resultB = SectionedFetchResult()
        resultB.record(.failure(.totals, attemptedAt: t0, error: .offline))
        snapshot.applyFetchResult(resultB, hostString: contextB.normalizedHost, context: contextB, at: t0)
        XCTAssertNil(snapshot.todayCost, "project A's totals must not appear under project B")
        XCTAssertTrue(snapshot.metrics.topModels.isEmpty, "project A's models must not appear under project B")
    }

    func testCompatibleContextMergesSections() {
        let conn = connection()
        let context = QueryContext(connection: conn, credentialRevision: 1, now: t0)

        var snapshot = UsageSnapshot.empty
        var first = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 10, totalsRefreshedAt: t0)
        )
        first.record(.success(.totals, attemptedAt: t0))
        first.topModels = [ModelCost(name: "gpt-4", cost: 8)]
        first.record(.success(.models, attemptedAt: t0))
        snapshot.applyFetchResult(first, hostString: context.normalizedHost, context: context, at: t0)

        // Totals-only update keeps the models section.
        var second = SectionedFetchResult(
            totals: DailyMetrics(totalCost: 12, totalsRefreshedAt: t0)
        )
        second.record(.success(.totals, attemptedAt: t0))
        snapshot.applyFetchResult(second, hostString: context.normalizedHost, context: context, at: t0)

        XCTAssertEqual(snapshot.todayCost, 12)
        XCTAssertEqual(snapshot.metrics.topModels.count, 1)
    }
}
