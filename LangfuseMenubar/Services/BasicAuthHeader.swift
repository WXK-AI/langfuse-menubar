import Foundation

enum BasicAuthHeader {
    /// Builds `Authorization: Basic …` value. Caller must not log the result.
    static func authorizationValue(publicKey: String, secretKey: String) -> String {
        let token = "\(publicKey):\(secretKey)"
        let data = Data(token.utf8)
        let encoded = data.base64EncodedString()
        return "Basic \(encoded)"
    }

    static func apply(to request: inout URLRequest, publicKey: String, secretKey: String) {
        let value = authorizationValue(publicKey: publicKey, secretKey: secretKey)
        request.setValue(value, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
    }
}
