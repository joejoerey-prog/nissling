import Foundation

// Milestone 14b2: turns the bytes of one Mail `.emlx` file into plain text. Pure and defensive:
// bad input gives an empty body, never a crash. Attachments are never decoded. Mail text is
// data only; nothing here acts on it.
enum EmlxReader {
    struct Parsed: Equatable, Sendable {
        let body: String
        // True when the message carries a List-Unsubscribe header (newsletters, marketing).
        let isBulk: Bool
        // The Message-ID header without its angle brackets, as Mail's AppleScript gives it. "" if absent.
        var messageID: String = ""
    }

    static let maxInputBytes = 2_000_000
    static let maxDepth = 5

    static let empty = Parsed(body: "", isBulk: false)

    static func parse(_ data: Data) -> Parsed {
        let bytes = Array(data.prefix(maxInputBytes))
        // First line: the byte count of the message that follows.
        guard let newline = bytes.firstIndex(of: 10),
              let count = Int(String(decoding: bytes[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces)),
              count > 0 else { return empty }
        let start = newline + 1
        let message = bytes[start..<min(bytes.count, start + count)]
        let text = latin1(normalised(Array(message)))
        let (headers, body) = split(text)
        guard !headers.isEmpty else { return empty }
        let isBulk = headers.contains { $0.name == "list-unsubscribe" }
        let messageID = (value("message-id", in: headers) ?? "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>")))
        let found = extract(headers: headers, body: body, depth: 0)
        let plain = found.plain.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !plain.isEmpty { return Parsed(body: plain, isBulk: isBulk, messageID: messageID) }
        let html = stripHTML(found.html.joined(separator: "\n"))
        return Parsed(body: html, isBulk: isBulk, messageID: messageID)
    }

    // MARK: Structure

    private struct Header {
        let name: String
        let value: String
    }

    // Each byte becomes one scalar, so nothing is lost until the charset is known.
    private static func latin1(_ bytes: [UInt8]) -> String {
        String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    private static func normalised(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for (index, byte) in bytes.enumerated() where !(byte == 13 && index + 1 < bytes.count && bytes[index + 1] == 10) {
            out.append(byte)
        }
        return out
    }

    // Headers (unfolded, names lower case) and the body, split at the first empty line.
    private static func split(_ text: String) -> ([Header], String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var headers: [Header] = []
        var index = 0
        while index < lines.count, !lines[index].isEmpty {
            let line = lines[index]
            if line.first == " " || line.first == "\t" {
                if let last = headers.popLast() {
                    headers.append(Header(name: last.name, value: last.value + " " + line.trimmingCharacters(in: .whitespaces)))
                }
            } else if let colon = line.firstIndex(of: ":") {
                headers.append(Header(name: line[..<colon].lowercased().trimmingCharacters(in: .whitespaces),
                                      value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            }
            index += 1
        }
        let body = index + 1 < lines.count ? lines[(index + 1)...].joined(separator: "\n") : ""
        return (headers, body)
    }

    private static func value(_ name: String, in headers: [Header]) -> String? {
        headers.first { $0.name == name }?.value
    }

    // A parameter such as boundary="x" or charset=utf-8.
    private static func parameter(_ name: String, in header: String) -> String? {
        for piece in header.split(separator: ";").dropFirst() {
            let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == name {
                return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    private static func extract(headers: [Header], body: String, depth: Int) -> (plain: [String], html: [String]) {
        let type = value("content-type", in: headers) ?? "text/plain"
        let kind = (type.split(separator: ";").first.map(String.init) ?? "text/plain").trimmingCharacters(in: .whitespaces).lowercased()
        let disposition = value("content-disposition", in: headers)?.lowercased() ?? ""
        // An attachment is never decoded.
        if disposition.hasPrefix("attachment") || disposition.contains("filename") || parameter("name", in: type) != nil {
            return ([], [])
        }
        if kind.hasPrefix("multipart/") {
            guard depth < maxDepth, let boundary = parameter("boundary", in: type), !boundary.isEmpty else { return ([], []) }
            var plain: [String] = [], html: [String] = []
            for part in parts(of: body, boundary: boundary) {
                let (partHeaders, partBody) = split(part)
                let inner = extract(headers: partHeaders, body: partBody, depth: depth + 1)
                plain += inner.plain
                html += inner.html
            }
            return (plain, html)
        }
        guard kind == "text/plain" || kind == "text/html" else { return ([], []) }
        let decoded = decodeText(body, encoding: value("content-transfer-encoding", in: headers)?.lowercased() ?? "",
                                 charset: parameter("charset", in: type))
        return kind == "text/html" ? ([], [decoded]) : ([decoded], [])
    }

    private static func parts(of body: String, boundary: String) -> [String] {
        let opening = "--" + boundary
        var result: [String] = []
        var current: [Substring]?
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == opening || trimmed == opening + "--" {
                if let current { result.append(current.joined(separator: "\n")) }
                current = trimmed == opening ? [] : nil
            } else if current != nil {
                current?.append(line)
            }
        }
        if let current { result.append(current.joined(separator: "\n")) }
        return result
    }

    // MARK: Text

    private static func decodeText(_ body: String, encoding: String, charset: String?) -> String {
        var bytes = body.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
        if encoding == "base64" {
            bytes = Array(Data(base64Encoded: String(body.filter { !$0.isWhitespace }), options: .ignoreUnknownCharacters) ?? Data())
        } else if encoding == "quoted-printable" {
            bytes = quotedPrintable(bytes)
        }
        let data = Data(bytes)
        if let charset = charset?.lowercased(), charset != "utf-8", charset != "utf8" {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) {
                return text
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func quotedPrintable(_ input: [UInt8]) -> [UInt8] {
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var out: [UInt8] = []
        var index = 0
        while index < input.count {
            let byte = input[index]
            if byte == 61 {
                if index + 1 < input.count, input[index + 1] == 10 {
                    index += 2
                    continue
                }
                if index + 2 < input.count, let high = hex(input[index + 1]), let low = hex(input[index + 2]) {
                    out.append(high << 4 | low)
                    index += 3
                    continue
                }
            }
            out.append(byte)
            index += 1
        }
        return out
    }

    // Crude on purpose: drops scripts, styles and tags, and decodes a few common entities.
    private static func stripHTML(_ html: String) -> String {
        var text = html
        for pattern in ["<style[^>]*>[\\s\\S]*?</style>", "<script[^>]*>[\\s\\S]*?</script>", "<[^>]*>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
