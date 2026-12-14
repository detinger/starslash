import AppKit
import SwiftUI

/// The app's look (Settings ▸ General ▸ Appearance).
enum AppSkin: String, CaseIterable, Identifiable, Sendable {
    /// The user's Obsidian theme (Obsidianite): dark only, flat cards with thin outlines.
    case obsidianite
    /// macOS: system colours that follow Light/Dark mode, Liquid Glass panels (macOS 26+;
    /// standard materials before that).
    case native

    var id: String { rawValue }
    var title: String {
        switch self {
        case .obsidianite: "Obsidianite (dark)"
        case .native: "macOS (Liquid Glass)"
        }
    }
}

/// The macOS look's Light or Dark (Settings ▸ General ▸ Appearance); Obsidianite is always dark.
enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    /// As System Settings ▸ Appearance says, following it when it changes.
    case auto
    case light
    case dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// The app's colour palette, in one place. Each colour resolves for the current skin and, in the
/// macOS skin, for Light or Dark mode, at the moment it is drawn. Obsidianite values follow the
/// user's Obsidian theme (Obsidianite by Benny Guo, MIT; see obsi-style.md); the preview page
/// uses the same values in Resources/Preview/preview.css.
enum AppTheme {
    /// Read by the colours' providers while drawing; set on the main thread by `apply(skin:)`.
    nonisolated(unsafe) static var skin: AppSkin = .obsidianite
    /// The macOS skin's Light or Dark; set by `WorkspaceModel.applySettings`.
    @MainActor static var mode: AppearanceMode = .auto

    /// A colour: a fixed Obsidianite value, or what `native` gives for the appearance it is drawn in.
    private static func color(_ obsidianite: UInt32, native: @escaping @Sendable (_ dark: Bool) -> NSColor) -> NSColor {
        let fixed = NSColor(hex: obsidianite)
        return NSColor(name: nil) { appearance in
            guard skin == .native else { return fixed }
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var resolved = fixed
            appearance.performAsCurrentDrawingAppearance {
                resolved = native(dark).usingColorSpace(.sRGB) ?? fixed
            }
            return resolved
        }
    }

    // Surfaces: pixel-sampled from the user's Obsidian screenshot (images/1.png).
    static let background = color(0x0F0E16) { _ in .textBackgroundColor }      // editor, preview, terminal
    static let window = color(0x0F0E16) { _ in .windowBackgroundColor }         // around the cards, status bar
    static let backgroundDeep = color(0x181620) { _ in .windowBackgroundColor } // title/tab strip, palette
    static let backgroundRaised = color(0x181620) { dark in NSColor.labelColor.withAlphaComponent(dark ? 0.08 : 0.05) } // code blocks
    static let activeTab = color(0x131821) { _ in .textBackgroundColor }
    static let border = color(0x34323B) { _ in .separatorColor }             // also the explorer tree guides
    static let paneBorder = color(0x2B2836) { _ in .separatorColor }         // outline of the workbench cards
    static let ribbonIcon = color(0x5A595E) { _ in .tertiaryLabelColor }     // inactive activity bar icons
    /// Under a hovered row or tab.
    static let hover = NSColor(name: nil) { appearance in
        skin == .native && appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
            ? NSColor.black.withAlphaComponent(0.05) : NSColor.white.withAlphaComponent(0.04)
    }

    // Text
    static let text = color(0xBEBEBE) { _ in .labelColor }
    static let heading = color(0xCEDBE4) { _ in .labelColor }                // H2–H6
    static let h1 = color(0x53B4D2) { _ in .labelColor }
    static let headingMarker = color(0x2D596B) { _ in .tertiaryLabelColor }  // the "##" in source mode
    static let headingUnderline = color(0xE0609A) { _ in .controlAccentColor } // under H2
    static let quote = color(0xBDBDBD) { _ in .secondaryLabelColor }
    static let link = color(0x6BCAFB) { _ in .linkColor }
    static let soft = color(0x7AA2F7) { _ in .secondaryLabelColor }          // status bar, secondary info
    static let italic = color(0xBB9AF7) { _ in .labelColor }
    static let bold = color(0x95C1F8) { _ in .labelColor }                   // start of the bold gradient
    static let boldEnd = color(0xD5BBF9) { _ in .labelColor }                // end of the bold gradient
    static let faint = color(0x5E6565) { _ in .tertiaryLabelColor }
    static let sidebarText = color(0xB3B3B3) { _ in .labelColor }
    static let chevron = color(0x728CD1) { _ in .tertiaryLabelColor }
    static let statusText = color(0x3D486D) { _ in .secondaryLabelColor }
    static let icon = color(0x9C9B9D) { _ in .secondaryLabelColor }

    // Accents
    static let accent = color(0x0FB6D6) { _ in .controlAccentColor }         // cyan: H1, active items, bullets
    static let accentBright = color(0x0ED2F7) { _ in .controlAccentColor }
    static let pink = color(0xF4569D) { _ in .systemPink }                   // secondary accent
    static let selection = color(0x263D92) { _ in .selectedTextBackgroundColor }

    // Code (Dracula; Xcode-like system colours in the macOS skin)
    static let codeText = color(0xCCCCCC) { _ in .labelColor }               // fenced code
    static let codeComment = color(0x6272A4) { _ in .secondaryLabelColor }
    static let codeString = color(0xF1FA8C) { _ in .systemRed }
    static let codeNumber = color(0xBD93F9) { _ in .systemPurple }

    // Fonts: Apple system fonts only, per the user. The editor is SF Mono throughout;
    // SF Pro is for app chrome and the preview.
    static func textFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func monoFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// Obsidianite is dark only; the macOS skin is Light or Dark as `mode` says (Auto: the system's).
    @MainActor
    static func applyAppearance() {
        // Not before NSApplication exists; applicationDidFinishLaunching applies it again.
        guard let app = NSApp else { return }
        switch (skin, mode) {
        case (.obsidianite, _), (.native, .dark): app.appearance = NSAppearance(named: .darkAqua)
        case (.native, .light): app.appearance = NSAppearance(named: .aqua)
        case (.native, .auto): app.appearance = nil
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    static let themeBackground = Color(nsColor: AppTheme.background)
    static let themeWindow = Color(nsColor: AppTheme.window)
    static let themeHover = Color(nsColor: AppTheme.hover)
    static let themeDeep = Color(nsColor: AppTheme.backgroundDeep)
    static let themeRaised = Color(nsColor: AppTheme.backgroundRaised)
    static let themeText = Color(nsColor: AppTheme.text)
    static let themeSoft = Color(nsColor: AppTheme.soft)
    static let themeAccent = Color(nsColor: AppTheme.accent)
    static let themePink = Color(nsColor: AppTheme.pink)
    static let themeActiveTab = Color(nsColor: AppTheme.activeTab)
    static let themeSidebarText = Color(nsColor: AppTheme.sidebarText)
    static let themeChevron = Color(nsColor: AppTheme.chevron)
    static let themeStatusText = Color(nsColor: AppTheme.statusText)
    static let themeIcon = Color(nsColor: AppTheme.icon)
    static let themePaneBorder = Color(nsColor: AppTheme.paneBorder)
    static let themeRibbonIcon = Color(nsColor: AppTheme.ribbonIcon)
    static let themeH1 = Color(nsColor: AppTheme.h1)
    static let themeHeading = Color(nsColor: AppTheme.heading)
    static let themeHeadingUnderline = Color(nsColor: AppTheme.headingUnderline)
}
