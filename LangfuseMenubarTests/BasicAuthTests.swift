import XCTest
@testable import LangfuseMenubar

final class BasicAuthTests: XCTestCase {
    func testBasicAuthEncoding() {
        // "user:pass" -> dXNlcjpwYXNz
        let value = BasicAuthHeader.authorizationValue(publicKey: "user", secretKey: "pass")
        XCTAssertEqual(value, "Basic dXNlcjpwYXNz")
    }

    func testBasicAuthWithSpecialCharacters() {
        let publicKey = "public-example"
        let secretKey = "secret/value+1"
        let value = BasicAuthHeader.authorizationValue(publicKey: publicKey, secretKey: secretKey)
        XCTAssertTrue(value.hasPrefix("Basic "))
        let b64 = String(value.dropFirst("Basic ".count))
        guard let data = Data(base64Encoded: b64),
              let decoded = String(data: data, encoding: .utf8) else {
            return XCTFail("Failed to decode basic auth payload")
        }
        XCTAssertEqual(decoded, "\(publicKey):\(secretKey)")
    }

    func testApplySetsAuthorizationHeader() {
        var request = URLRequest(url: URL(string: "https://example.com")!)
        BasicAuthHeader.apply(to: &request, publicKey: "pk", secretKey: "sk")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic cGs6c2s=")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
    }
}
