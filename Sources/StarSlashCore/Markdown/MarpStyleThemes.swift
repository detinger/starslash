import Foundation

/// Marp themes made from the style library (ADR 0009): each style with a `docx.json` (the colours
/// and fonts its Word export is made from) is also a deck theme of the same name, so a deck that
/// says `theme: latte` looks like the latte documents. The theme builds on Marp's `default` theme
/// (its layout, code highlighting, math and fitting headings) with the style's colours, fonts and
/// rules. Made in memory from the library's files, which are only read.
public enum MarpStyleThemes {
    /// What a theme is made from: `docx.json`'s values, with the library's own defaults for the
    /// keys it may leave out (as `make-reference-docx.py` fills them in). Colours are `#rrggbb`.
    public struct Palette: Equatable, Sendable {
        public var font: String
        public var headingFont: String
        public var mono: String
        public var ink: String
        public var heading: String
        public var accent: String
        public var muted: String
        public var tint: String
        public var rule: String
        public var code: String
        public var tableHead: String
        public var tableHeadText: String
        public var page: String
        public var h2: String
        public var h3: String
        public var link: String
        public var stripe: String
        public var h1RuleColor: String
        public var h2RuleColor: String
        /// The rules above a title and a section heading, in eighths of a point (0: none).
        public var h1Rule: Double
        public var h2Rule: Double

        public var isDark: Bool { RGBAColor(hex: page)?.isDark ?? false }
    }

    /// The largest `docx.json` read.
    static let maximumBytes = 64 * 1024

    /// The palette in a style's `docx.json`, or nil when the file lacks a colour the library
    /// requires or is not JSON.
    public static func palette(_ data: Data) -> Palette? {
        guard data.count <= maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func color(_ key: String) -> String? {
            guard let value = object[key] as? String else { return nil }
            let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
            return "#" + hex.lowercased()
        }
        func number(_ key: String, _ fallback: Double) -> Double {
            (object[key] as? NSNumber)?.doubleValue ?? fallback
        }
        guard let ink = color("ink"), let heading = color("heading"), let accent = color("accent"),
              let muted = color("muted"), let tint = color("tint"), let rule = color("rule"),
              let code = color("code_bg"), let tableHead = color("table_head_bg"),
              let tableHeadText = color("table_head_text") else { return nil }
        let font = fontName(object["font"]) ?? "Helvetica Neue"
        return Palette(
            font: font,
            headingFont: fontName(object["heading_font"]) ?? font,
            mono: fontName(object["mono"]) ?? "Menlo",
            ink: ink, heading: heading, accent: accent, muted: muted, tint: tint, rule: rule, code: code,
            tableHead: tableHead, tableHeadText: tableHeadText,
            page: color("page_bg") ?? "#ffffff",
            h2: color("h2") ?? heading,
            h3: color("h3") ?? heading,
            link: color("link") ?? accent,
            stripe: color("stripe") ?? tint,
            h1RuleColor: color("h1_rule_color") ?? accent,
            h2RuleColor: color("h2_rule_color") ?? rule,
            h1Rule: max(0, number("h1_rule", 30)),
            h2Rule: max(0, number("h2_rule", 6)))
    }

    /// A font family as CSS may quote it: letters, digits, spaces and a few marks only.
    private static func fontName(_ value: Any?) -> String? {
        guard let name = (value as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name.count <= 64,
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " -_.".unicodeScalars.contains($0) })
        else { return nil }
        return name
    }

    /// Whether `name` can be a theme's name here: what Marp's `@theme` comment and a deck's
    /// `theme:` both carry as written.
    public static func isThemeName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64
            && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0) }
    }

    private static let serifFamilies: Set<String> = [
        "georgia", "times", "times new roman", "cambria", "garamond", "palatino", "charter", "iowan old style",
        "baskerville", "book antiqua", "minion pro", "new york",
    ]

    /// A family with fallbacks on a Mac that lacks it (Aptos ships with Office).
    static func stack(_ family: String) -> String {
        let fallback = serifFamilies.contains(family.lowercased())
            ? #""Iowan Old Style", "Times New Roman", serif"#
            : #""Helvetica Neue", Arial, sans-serif"#
        return "\"\(family)\", " + fallback
    }

    static func monoStack(_ family: String) -> String {
        "\"\(family)\", \"SF Mono\", Menlo, monospace"
    }

    /// A rule's width on a 1280-pixel slide for `eighths` of a point on an A4 page (a slide is
    /// about 1.6 times as wide as the page's column); at least a pixel when there is a rule.
    static func ruleWidth(_ eighths: Double) -> Int {
        eighths <= 0 ? 0 : max(1, Int((eighths / 8 * 96 / 72 * 1.6).rounded()))
    }

    /// The theme's CSS: `name` must pass `isThemeName`.
    public static func css(name: String, palette p: Palette) -> String {
        let h1 = ruleWidth(p.h1Rule), h2 = ruleWidth(p.h2Rule)
        return """
        /* @theme \(name) */
        /* @auto-scaling true */
        /* @size 16:9 1280px 720px */
        /* @size 4:3 960px 720px */
        /* Made by StarSlash from the style library's “\(name)” style (its docx.json). */
        @import 'default';

        section {
          color-scheme: \(p.isDark ? "dark" : "light");
          --fgColor-default: \(p.ink);
          --fgColor-muted: \(p.muted);
          --fgColor-accent: \(p.link);
          --bgColor-default: \(p.page);
          --bgColor-muted: \(p.stripe);
          --bgColor-neutral-muted: \(p.code);
          --bgColor-attention-muted: \(p.tint);
          --borderColor-default: \(p.rule);
          --borderColor-muted: \(p.rule);
          --focus-outlineColor: \(p.accent);
          --h1-color: \(p.heading);
          --heading-strong-color: \(p.accent);
          --header-footer-color: \(p.muted);
          --paginate-color: \(p.muted);
          --fontStack-sansSerif: \(stack(p.font));
          --fontStack-monospace: \(monoStack(p.mono));
          background-color: \(p.page);
          color: \(p.ink);
          font-family: \(stack(p.font));
        }

        section h1, section h2, section h3, section h4, section h5, section h6 {
          font-family: \(stack(p.headingFont));
          color: \(p.heading);
        }

        section h1 {
          border-bottom: 0;
          padding-bottom: 0;
        \(h1 > 0 ? "  border-top: \(h1)px solid \(p.h1RuleColor);\n  padding-top: .3em;" : "  border-top: 0;")
        }

        section h2 {
          color: \(p.h2);
          border-bottom: 0;
          padding-bottom: 0;
        \(h2 > 0 ? "  border-top: \(h2)px solid \(p.h2RuleColor);\n  padding-top: .25em;" : "  border-top: 0;")
        }

        section h3 { color: \(p.h3); }
        section a { color: \(p.link); }
        section li::marker { color: \(p.accent); }
        section blockquote { color: \(p.muted); border-left-color: \(p.accent); }
        section code, section kbd, section pre, section samp { font-family: \(monoStack(p.mono)); }
        section pre { background-color: \(p.code); border: 1px solid \(p.rule); }
        section table tr { background-color: \(p.page); border-top-color: \(p.rule); }
        section table tr:nth-child(2n) { background-color: \(p.stripe); }
        section table th, section table td { border-color: \(p.rule); }
        section table th { background-color: \(p.tableHead); color: \(p.tableHeadText); }
        section mark { background-color: \(p.tint); }

        /* A title or closing slide: <!-- _class: lead --> */
        section.lead {
          display: flex;
          flex-direction: column;
          justify-content: center;
          text-align: center;
        }
        section.lead h1 { font-size: 2.4em; border-top: 0; padding-top: 0; }
        section.lead h1 + p { color: \(p.accent); }
        section.lead ul, section.lead ol { text-align: left; align-self: center; }

        """
    }

    /// A theme made from the library: its name (the style's) and its CSS.
    public struct Theme: Equatable, Sendable {
        public var name: String
        public var css: String
    }

    /// Every library style with a usable `docx.json`, by name. Call off the main actor.
    public static func themes(in library: StyleLibrary) -> [Theme] {
        library.styles().compactMap { style in
            guard isThemeName(style.name), let url = style.docxConfig,
                  let data = try? Data(contentsOf: url), let palette = palette(data) else { return nil }
            return Theme(name: style.name, css: css(name: style.name, palette: palette))
        }
    }
}
