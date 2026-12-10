import Foundation
import Testing
@testable import StarSlashCore

@Suite struct TextFileCodecTests {
    // MARK: Encodings

    @Test func plainUTF8() throws {
        let data = Data("Čćžšđ — emoji 🚀\n".utf8)
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.text == "Čćžšđ — emoji 🚀\n")
        #expect(decoded.format == .default)
        #expect(try TextFileCodec.encode(decoded.text, format: decoded.format) == data)
    }

    @Test func emptyFile() throws {
        let decoded = try TextFileCodec.decode(Data())
        #expect(decoded.text == "")
        #expect(decoded.format == .default)
        #expect(try TextFileCodec.encode("", format: decoded.format).isEmpty)
    }

    @Test func utf8BOMIsStrippedAndRestored() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("# Naslov\nčćž\n".utf8)
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.text == "# Naslov\nčćž\n")
        #expect(!decoded.text.hasPrefix("\u{FEFF}"))
        #expect(decoded.format.hasBOM)
        #expect(decoded.format.encoding == .utf8)
        #expect(decoded.format.encodingName == "UTF-8 BOM")
        #expect(try TextFileCodec.encode(decoded.text, format: decoded.format) == data)
    }

    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16WithBOM(_ encoding: String.Encoding) throws {
        let text = "Đurđevac 🚀\r\nčćžšđ\r\n"
        let bom: [UInt8] = encoding == .utf16LittleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]
        let data = Data(bom) + text.data(using: encoding)!
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.text == "Đurđevac 🚀\nčćžšđ\n")
        #expect(decoded.format.encoding == encoding)
        #expect(decoded.format.hasBOM)
        #expect(decoded.format.lineEnding == .crlf)
        #expect(!decoded.format.isGuessedEncoding)
        #expect(try TextFileCodec.encode(decoded.text, format: decoded.format) == data)
    }

    @Test func cp1250CroatianFallbackIsFlaggedAsGuessed() throws {
        // "čćžšđ ČĆŽŠĐ" in Windows-1250.
        let bytes: [UInt8] = [0xE8, 0xE6, 0x9E, 0x9A, 0xF0, 0x20, 0xC8, 0xC6, 0x8E, 0x8A, 0xD0, 0x0A]
        let data = Data(bytes)
        #expect(String(data: data, encoding: .utf8) == nil)
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.text == "čćžšđ ČĆŽŠĐ\n")
        #expect(decoded.format.encoding == .windowsCP1250)
        #expect(decoded.format.isGuessedEncoding)
        #expect(decoded.format.encodingName == "Windows-1250")
        #expect(try TextFileCodec.encode(decoded.text, format: decoded.format) == data)
    }

    @Test func binaryDataIsUndecodable() {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0xFF, 0x10])
        #expect(throws: TextCodecError.self) { try TextFileCodec.decode(data) }
    }

    @Test func unencodableCharactersThrow() {
        var format = TextFormat.default
        format.encoding = .windowsCP1250
        format.isGuessedEncoding = true
        #expect(throws: TextCodecError.self) { try TextFileCodec.encode("emoji 🚀", format: format) }
        do {
            _ = try TextFileCodec.encode("日本語", format: format)
            Issue.record("expected an error")
        } catch let error as TextCodecError {
            guard case .unencodable(let name) = error else { Issue.record("wrong case \(error)"); return }
            #expect(name == "Windows-1250")
            #expect(error.errorDescription?.contains("Windows-1250") == true)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    // MARK: Line endings

    @Test(arguments: [
        ("a\nb\n\nc", LineEnding.lf),
        ("a\r\nb\r\n\r\nc\r\n", .crlf),
        ("a\rb\r\rc\r", .cr),
        ("čćž\r\nšđ 🚀\r\n", .crlf),
        ("\r\n", .crlf),
        ("\r", .cr),
        ("no newline", .lf),
    ])
    func singleLineEndingRoundTrips(_ source: String, _ expected: LineEnding) throws {
        let data = Data(source.utf8)
        let decoded = try TextFileCodec.decode(data)
        #expect(decoded.format.lineEnding == expected)
        // Check scalars: "\r\n" is one Character, so `String.contains("\r")` would miss it.
        #expect(!decoded.text.unicodeScalars.contains("\r"), "buffer must use \\n only: \(decoded.text.debugDescription)")
        #expect(try TextFileCodec.encode(decoded.text, format: decoded.format) == data)
    }

    @Test func crlfBufferHasOneNewlinePerLine() throws {
        let decoded = try TextFileCodec.decode(Data("a\r\nb\r\nc".utf8))
        #expect(decoded.text == "a\nb\nc")
        #expect(decoded.text.split(separator: "\n").count == 3)
        #expect(decoded.text.utf8.count == 5)
    }

    @Test func mixedLineEndingsNormaliseToDominant() throws {
        let decoded = try TextFileCodec.decode(Data("a\r\nb\r\nc\nd\re\r\n".utf8))
        #expect(decoded.text == "a\nb\nc\nd\ne\n")
        #expect(decoded.format.lineEnding == .crlf)
        let encoded = try TextFileCodec.encode(decoded.text, format: decoded.format)
        #expect(encoded == Data("a\r\nb\r\nc\r\nd\r\ne\r\n".utf8))

        let mostlyLF = try TextFileCodec.decode(Data("a\nb\nc\r\nd".utf8))
        #expect(mostlyLF.format.lineEnding == .lf)
        #expect(mostlyLF.text == "a\nb\nc\nd")
    }

    @Test func encodeConvertsBufferNewlines() throws {
        var format = TextFormat.default
        format.lineEnding = .crlf
        #expect(try TextFileCodec.encode("x\ny\n", format: format) == Data("x\r\ny\r\n".utf8))
        format.lineEnding = .cr
        #expect(try TextFileCodec.encode("x\ny\n", format: format) == Data("x\ry\r".utf8))
    }

    @Test func strayCarriageReturnsInBufferAreNotDoubled() throws {
        var format = TextFormat.default
        format.lineEnding = .crlf
        // A buffer that somehow still contains CRLF (pasted text) must not be saved as "\r\r\n".
        #expect(try TextFileCodec.encode("x\r\ny\n", format: format) == Data("x\r\ny\r\n".utf8))
        format.lineEnding = .lf
        #expect(try TextFileCodec.encode("x\r\ny", format: format) == Data("x\ny".utf8))
    }
}
