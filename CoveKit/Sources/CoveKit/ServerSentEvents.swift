import Foundation

public struct ServerSentEvent: Equatable, Sendable {
    public let name: String
    public let data: String

    /// 解析一段完整的事件流。
    static func parse(_ text: String) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        var name = "message"
        var data: [String] = []
        func value(_ line: Substring, after field: String) -> String {
            let rest = line.dropFirst(field.count)
            return String(rest.first == " " ? rest.dropFirst() : rest)
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                if !data.isEmpty { events.append(.init(name: name, data: data.joined(separator: "\n"))) }
                name = "message"
                data = []
            } else if line.hasPrefix("event:") {
                name = value(line, after: "event:")
            } else if line.hasPrefix("data:") {
                data.append(value(line, after: "data:"))
            }
        }
        if !data.isEmpty { events.append(.init(name: name, data: data.joined(separator: "\n"))) }
        return events
    }
}
