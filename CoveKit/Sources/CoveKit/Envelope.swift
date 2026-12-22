import Foundation

/// Cloudreve 的常规接口都回 HTTP 200，成败看 `code`。
struct EnvelopeHead: Decodable {
    struct Failure: Decodable { let code: Int }
    let code: Int
    let msg: String?
    let failures: [String: Failure]?

    enum CodingKeys: String, CodingKey { case code, msg, failures = "aggregated_error" }

    var error: CloudreveError {
        .server(code: code, message: msg ?? "", failures: (failures ?? [:]).mapValues(\.code))
    }
}

struct EnvelopeBody<Value: Decodable>: Decodable { let data: Value }

enum CloudreveJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "看不懂的时间：\(text)")
            }
            return date
        }
        return decoder
    }

    /// Go 的时间，小数位 0 到 9 位都有，系统的解析器认不全，小数部分自己算。
    static func date(from text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else { return try? Date(text, strategy: .iso8601) }
        let digits = text[text.index(after: dot)...].prefix(while: \.isNumber)
        let whole = text[..<dot] + text[digits.endIndex...]
        guard let base = try? Date(String(whole), strategy: .iso8601), let fraction = Double("0." + digits) else { return nil }
        return base.addingTimeInterval(fraction)
    }
}
