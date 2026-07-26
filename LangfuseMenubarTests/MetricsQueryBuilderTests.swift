import XCTest
@testable import LangfuseMenubar

final class MetricsQueryBuilderTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 1_733_011_200)
    private var to: Date { from.addingTimeInterval(86_400) }

    func testTodayCostQueryStructure() throws {
        let query = MetricsQueryBuilder.todayCostQuery(from: from, to: to)

        XCTAssertEqual(query.view, "observations")
        XCTAssertEqual(query.metrics.count, 1)
        XCTAssertEqual(query.metrics[0].measure, "totalCost")
        XCTAssertEqual(query.metrics[0].aggregation, "sum")
        XCTAssertTrue(query.dimensions.isEmpty)
        XCTAssertTrue(query.filters.isEmpty)
        XCTAssertTrue(query.orderBy.isEmpty)
        XCTAssertEqual(query.config.row_limit, 10)
        XCTAssertTrue(query.fromTimestamp.hasSuffix("Z") || query.fromTimestamp.contains("+00:00"))
        XCTAssertTrue(query.toTimestamp.hasSuffix("Z") || query.toTimestamp.contains("+00:00"))
    }

    func testTodayCostQueryJSONEncoding() throws {
        let from = Date(timeIntervalSince1970: 0)
        let to = Date(timeIntervalSince1970: 86_400)
        let json = try MetricsQueryBuilder.todayCostQueryJSONString(from: from, to: to)

        let data = Data(json.utf8)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(object)
        XCTAssertEqual(object?["view"] as? String, "observations")
        let metrics = object?["metrics"] as? [[String: Any]]
        XCTAssertEqual(metrics?.first?["measure"] as? String, "totalCost")
        XCTAssertEqual(metrics?.first?["aggregation"] as? String, "sum")
        let config = object?["config"] as? [String: Any]
        XCTAssertEqual(config?["row_limit"] as? Int, 10)
    }

    func testDictionaryForm() {
        let from = Date(timeIntervalSince1970: 0)
        let to = Date(timeIntervalSince1970: 86_400)
        let dict = MetricsQueryBuilder.todayCostQueryDictionary(from: from, to: to)
        XCTAssertEqual(dict["view"] as? String, "observations")
    }

    func testDailyTotalsQueryStructure() throws {
        let query = MetricsQueryBuilder.dailyTotalsQuery(from: from, to: to)

        XCTAssertEqual(query.view, "observations")
        XCTAssertEqual(query.metrics.count, 5)
        XCTAssertEqual(query.metrics.map(\.measure), [
            "totalCost", "totalTokens", "count", "latency", "latency"
        ])
        XCTAssertEqual(query.metrics.map(\.aggregation), [
            "sum", "sum", "count", "avg", "p95"
        ])
        XCTAssertTrue(query.dimensions.isEmpty)
        XCTAssertTrue(query.orderBy.isEmpty)
        XCTAssertEqual(query.config.row_limit, 10)
    }

    func testDailyTotalsQueryJSONEncoding() throws {
        let json = try MetricsQueryBuilder.encodeToJSONString(
            MetricsQueryBuilder.dailyTotalsQuery(from: from, to: to)
        )
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let metrics = object?["metrics"] as? [[String: Any]]
        XCTAssertEqual(metrics?.count, 5)
        XCTAssertEqual((object?["dimensions"] as? [Any])?.count, 0)
    }

    func testUsageByModelQueryStructureAndJSON() throws {
        let query = MetricsQueryBuilder.usageByModelQuery(from: from, to: to)

        XCTAssertEqual(
            query.metrics.map(\.measure),
            ["totalCost", "inputTokens", "outputTokens", "totalTokens", "count"]
        )
        XCTAssertEqual(
            query.metrics.map(\.aggregation),
            ["sum", "sum", "sum", "sum", "count"]
        )
        XCTAssertEqual(query.dimensions.map(\.field), ["providedModelName"])
        XCTAssertEqual(query.orderBy.first?.field, "sum_totalCost")
        XCTAssertEqual(query.orderBy.first?.direction, "desc")
        XCTAssertEqual(query.config.row_limit, 10)

        let json = try MetricsQueryBuilder.encodeToJSONString(query)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let metrics = object?["metrics"] as? [[String: Any]]
        XCTAssertEqual(metrics?.count, 5)
    }

    func testCostByModelQueryStructureAndJSON() throws {
        let query = MetricsQueryBuilder.costByModelQuery(from: from, to: to)

        XCTAssertEqual(query.metrics.count, 1)
        XCTAssertEqual(query.metrics[0].measure, "totalCost")
        XCTAssertEqual(query.metrics[0].aggregation, "sum")
        XCTAssertEqual(query.dimensions.count, 1)
        XCTAssertEqual(query.dimensions[0].field, "providedModelName")
        XCTAssertEqual(query.orderBy.count, 1)
        XCTAssertEqual(query.orderBy[0].field, "sum_totalCost")
        XCTAssertEqual(query.orderBy[0].direction, "desc")
        XCTAssertEqual(query.config.row_limit, 10)

        let json = try MetricsQueryBuilder.encodeToJSONString(query)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let dimensions = object?["dimensions"] as? [[String: Any]]
        XCTAssertEqual(dimensions?.first?["field"] as? String, "providedModelName")
        let orderBy = object?["orderBy"] as? [[String: Any]]
        XCTAssertEqual(orderBy?.first?["field"] as? String, "sum_totalCost")
        XCTAssertEqual(orderBy?.first?["direction"] as? String, "desc")
        let config = object?["config"] as? [String: Any]
        XCTAssertEqual(config?["row_limit"] as? Int, 10)
    }

    func testCountByLevelQueryStructureAndJSON() throws {
        let query = MetricsQueryBuilder.countByLevelQuery(from: from, to: to)

        XCTAssertEqual(query.metrics.count, 1)
        XCTAssertEqual(query.metrics[0].measure, "count")
        XCTAssertEqual(query.metrics[0].aggregation, "count")
        XCTAssertEqual(query.dimensions.count, 1)
        XCTAssertEqual(query.dimensions[0].field, "level")
        XCTAssertEqual(query.config.row_limit, 10)

        let json = try MetricsQueryBuilder.encodeToJSONString(query)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let dimensions = object?["dimensions"] as? [[String: Any]]
        XCTAssertEqual(dimensions?.first?["field"] as? String, "level")
    }

    func testWeeklyCostSeriesQueryEncoding() throws {
        let from = Date(timeIntervalSince1970: 1_700_000_000)
        let to = from.addingTimeInterval(3600)
        let query = MetricsQueryBuilder.weeklyCostSeriesQuery(from: from, to: to)

        XCTAssertEqual(query.view, "observations")
        XCTAssertEqual(query.metrics.map(\.measure), ["totalCost"])
        XCTAssertEqual(query.metrics.map(\.aggregation), ["sum"])
        XCTAssertTrue(query.dimensions.isEmpty)
        XCTAssertEqual(query.timeDimension?.granularity, "day")
        XCTAssertEqual(query.orderBy.map(\.field), ["time_dimension"])
        XCTAssertEqual(query.orderBy.map(\.direction), ["asc"])
        XCTAssertEqual(query.config.row_limit, 10)

        let json = try MetricsQueryBuilder.encodeToJSONString(query)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let timeDimension = try XCTUnwrap(object["timeDimension"] as? [String: Any])
        XCTAssertEqual(timeDimension["granularity"] as? String, "day")
        let orderBy = try XCTUnwrap(object["orderBy"] as? [[String: Any]])
        XCTAssertEqual(orderBy.first?["field"] as? String, "time_dimension")
        XCTAssertEqual(orderBy.first?["direction"] as? String, "asc")
    }

    /// Metrics API v2 supports one dimensions set per query — never dual-group.
    func testNoDualDimensionQueryExists() {
        let totals = MetricsQueryBuilder.dailyTotalsQuery(from: from, to: to)
        let models = MetricsQueryBuilder.costByModelQuery(from: from, to: to)
        let levels = MetricsQueryBuilder.countByLevelQuery(from: from, to: to)

        XCTAssertTrue(totals.dimensions.isEmpty)
        XCTAssertEqual(models.dimensions.map(\.field), ["providedModelName"])
        XCTAssertEqual(levels.dimensions.map(\.field), ["level"])
        // Each query has at most one dimension field.
        for query in [totals, models, levels] {
            XCTAssertLessThanOrEqual(query.dimensions.count, 1)
        }
    }
}
