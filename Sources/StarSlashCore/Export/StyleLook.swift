import Foundation

/// How a preview style looks, read from the preview page with that style applied (the computed
/// colours and fonts of a fixed sample), for the style cards. Colours are `#rrggbbaa` in sRGB;
/// fonts are CSS font-family lists as the page computed them.
public struct StyleLook: Codable, Equatable, Sendable {
    public var background: String
    public var text: String
    public var heading: String
    public var subheading: String
    public var link: String
    /// The rule a title carries (a border above or below `h1`), if any.
    public var titleRule: String?
    public var codeBackground: String
    public var codeText: String
    public var tableHead: String
    public var tableHeadText: String
    public var quoteBar: String?
    public var bodyFont: String
    public var headingFont: String
    public var codeFont: String
    public var headingWeight: Int

    /// From the extraction script's answer (`StyleLooks` in the app): strings only, any missing
    /// value falls back to something readable.
    public init(page values: [String: String], fallbackBackground: String) {
        func color(_ key: String) -> String? {
            guard let value = values[key], let parsed = RGBAColor(hex: value), parsed.alpha > 0 else { return nil }
            return parsed.hex
        }
        func width(_ key: String) -> Double { Double(values[key]?.replacingOccurrences(of: "px", with: "") ?? "") ?? 0 }
        background = color("background") ?? fallbackBackground
        text = color("text") ?? (RGBAColor(hex: background)?.isDark == true ? "#e6e6e6ff" : "#1f1f1fff")
        heading = color("heading") ?? text
        subheading = color("subheading") ?? heading
        link = color("link") ?? heading
        if width("titleTopWidth") >= 2, let top = color("titleTop") {
            titleRule = top
        } else if width("titleBottomWidth") >= 1, let bottom = color("titleBottom") {
            titleRule = bottom
        } else {
            titleRule = nil
        }
        codeBackground = color("codeBackground") ?? background
        codeText = color("codeText") ?? text
        tableHead = color("tableHead") ?? codeBackground
        tableHeadText = color("tableHeadText") ?? text
        quoteBar = width("quoteBarWidth") >= 1 ? color("quoteBar") : nil
        bodyFont = values["bodyFont"] ?? "sans-serif"
        headingFont = values["headingFont"] ?? bodyFont
        codeFont = values["codeFont"] ?? "monospace"
        headingWeight = Int(values["headingWeight"] ?? "") ?? 700
    }

    /// The colours worth showing as swatches, without repeats: page, text, headings, links, code,
    /// the title's rule, the table head.
    public var swatches: [String] {
        var seen: Set<String> = []
        return [background, text, heading, link, titleRule, codeBackground, tableHead].compactMap { $0 }
            .filter { seen.insert($0).inserted }
    }

    /// The first family of a CSS font-family list, unquoted (`"Aptos", Arial` → `Aptos`).
    public static func firstFamily(_ list: String) -> String {
        families(list).first ?? list
    }

    /// A CSS font-family list as names, unquoted, in order.
    public static func families(_ list: String) -> [String] {
        list.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }.filter { !$0.isEmpty }
    }
}

/// An sRGB colour with alpha, 0–255 each.
public struct RGBAColor: Equatable, Sendable {
    public var red, green, blue, alpha: Int

    public init(red: Int, green: Int, blue: Int, alpha: Int = 255) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    /// `#rgb`, `#rrggbb` or `#rrggbbaa`.
    public init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        guard digits.hasPrefix("#") else { return nil }
        digits.removeFirst()
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        if digits.count == 6 { digits += "ff" }
        guard digits.count == 8, let value = UInt32(digits, radix: 16) else { return nil }
        red = Int(value >> 24 & 0xFF); green = Int(value >> 16 & 0xFF); blue = Int(value >> 8 & 0xFF); alpha = Int(value & 0xFF)
    }

    public var hex: String { String(format: "#%02x%02x%02x%02x", red, green, blue, alpha) }

    /// Relative luminance below the middle grey: light text reads on it.
    public var isDark: Bool {
        (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255 < 0.5
    }
}
