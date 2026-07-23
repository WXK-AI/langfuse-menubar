import XCTest
@testable import LangfuseMenubar

final class MetricsQueryBuilderTests: XCTestCase {
    func testTodayCostQueryStructure() throws {
        let from = Date(timeIntervalSince1970: 1_733_011_200)
        let to = from.addingTimeInterval(86_400)
        let query = MetricsQueryBuilder.todayCostQuery(from: from, to: to)

        XCTAssertEqual(query.view, "observations")
        XCTAssertEqual(query.metrics.count, 1)
        XCTAssertEqual(query.metrics[0].measure, "totalCost")
        XCTAssertEqual(query.metrics[0].aggregation, "sum")
        XCTAssertTrue(query.dimensions.isEmpty)
        XCTAssertTrue(query.filters.isEmpty)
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
}
