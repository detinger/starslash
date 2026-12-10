import Foundation

public enum LineEnding: String, Sendable, Codable {
    case lf = "LF", crlf = "CRLF", cr = "CR"

    var sequence: String {
        switch self {
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }
}

/// How a file's bytes map to the editor buffer. The buffer always uses `\n`; the original
/// encoding, BOM and dominant line ending are restored on save.
public struct TextFormat: Sendable, Equatable {
    public var encoding: String.Encoding
    public var hasBOM: Bool
    public var lineEnding: LineEnding
    /// True when the bytes were not valid UTF-8/UTF-16 and a legacy single-byte encoding was guessed.
    public var isGuessedEncoding: Bool

    public static let `default` = TextFormat(encoding: .utf8, hasBOM: false, lineEnding: .lf, isGuessedEncoding: false)

    public var encodingName: String {
        switch encoding {
        case .utf8: hasBOM ? "UTF-8 BOM" : "UTF-8"
        case .utf16LittleEndian: "UTF-16 LE"
        case .utf16BigEndian: "UTF-16 BE"
        case .windowsCP1250: "Windows-1250"
        default: String.localizedName(of: encoding)
        }
    }
}

public struct DecodedText: Sendable {
    public var text: String
    public var format: TextFormat
}

public enum TextCodecError: Error, LocalizedError {
    case undecodable
    case unencodable(String)

    public var errorDescription: String? {
        switch self {
        case .undecodable: "The file is not readable as text."
        case .unencodable(let name): "The text contains characters that cannot be saved as \(name)."
        }
    }
}

public enum TextFileCodec {
    public static func decode(_ data: Data) throws -> DecodedText {
        let bytes = [UInt8](data.prefix(3))
        var format = TextFormat.default
        let text: String

        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            format.hasBOM = true
            guard let s = String(data: data.dropFirst(3), encoding: .utf8) else { throw TextCodecError.undecodable }
            text = s
        } else if bytes.starts(with: [0xFF, 0xFE]) {
            format.encoding = .utf16LittleEndian; format.hasBOM = true
            guard let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) else { throw TextCodecError.undecodable }
            text = s
        } else if bytes.starts(with: [0xFE, 0xFF]) {
            format.encoding = .utf16BigEndian; format.hasBOM = true
            guard let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) else { throw TextCodecError.undecodable }
            text = s
        } else if let s = String(data: data, encoding: .utf8) {
            text = s
        } else if !data.contains(0), let s = String(data: data, encoding: .windowsCP1250) {
            // Legacy Central European (Croatian) text is the most likely non-UTF-8 input for this user base.
            format.encoding = .windowsCP1250; format.isGuessedEncoding = true
            text = s
        } else {
            throw TextCodecError.undecodable
        }

        format.lineEnding = dominantLineEnding(in: text)
        return DecodedText(text: normalizeLineEndings(text), format: format)
    }

    public static func encode(_ text: String, format: TextFormat) throws -> Data {
        // Normalise first so stray CRs in the buffer (e.g. pasted CRLF text) never become "\r\r\n".
        let normalized = normalizeLineEndings(text)
        let withEndings = format.lineEnding == .lf ? normalized : normalized.replacingOccurrences(of: "\n", with: format.lineEnding.sequence)
        guard var data = withEndings.data(using: format.encoding, allowLossyConversion: false) else {
            throw TextCodecError.unencodable(format.encodingName)
        }
        if format.hasBOM {
            switch format.encoding {
            case .utf8: data.insert(contentsOf: [0xEF, 0xBB, 0xBF], at: 0)
            case .utf16LittleEndian: data.insert(contentsOf: [0xFF, 0xFE], at: 0)
            case .utf16BigEndian: data.insert(contentsOf: [0xFE, 0xFF], at: 0)
            default: break
            }
        }
        return data
    }

    static func normalizeLineEndings(_ text: String) -> String {
        // Check bytes, not Characters: "\r\n" is a single grapheme, so `text.contains("\r")` is false
        // for CRLF-only text and the buffer would keep its CRs (each save would then add another).
        guard text.utf8.contains(UInt8(ascii: "\r")) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func dominantLineEnding(in text: String) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r":
                if previousWasCR { cr += 1 }
                previousWasCR = true
            case "\n":
                if previousWasCR { crlf += 1 } else { lf += 1 }
                previousWasCR = false
            default:
                if previousWasCR { cr += 1 }
                previousWasCR = false
            }
        }
        if previousWasCR { cr += 1 }
        if crlf > lf && crlf >= cr { return .crlf }
        if cr > lf && cr > crlf { return .cr }
        return .lf
    }
}
