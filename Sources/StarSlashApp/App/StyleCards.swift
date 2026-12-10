import AppKit
import StarSlashCore
import SwiftUI

/// One choice among the style cards: `name` is what choosing it picks (`nil`: no style named).
struct StyleCardChoice: Identifiable, Equatable {
    var title: String
    var name: String?
    var picture: Picture
    var id: String { name ?? "" }

    /// What a card answers to in `ScrollViewProxy.scrollTo`.
    static func cardID(_ name: String?) -> String { "style-card:" + (name ?? "") }

    enum Picture: Equatable {
        /// The app's own look, as the preview shows a note without a style.
        case appLook
        case style(URL)
        /// A style without a style.css: nothing to show.
        case none

        var request: StyleThumbnails.Request? {
            switch self {
            case .appLook: StyleThumbnails.Request(css: nil)
            case .style(let css): StyleThumbnails.Request(css: css)
            case .none: nil
            }
        }
    }

    /// The preview's choices: its own look, then each style of the library that has a style.css.
    @MainActor static func preview(in library: StyleLibrary?) -> [StyleCardChoice] {
        let styles = library?.styles().filter { $0.css != nil } ?? []
        return [StyleCardChoice(title: "Default", name: nil, picture: .appLook)] + styles.map(choice)
    }

    static func choice(_ style: ExportStyle) -> StyleCardChoice {
        StyleCardChoice(title: style.name, name: style.name, picture: style.css.map(Picture.style) ?? .none)
    }
}

/// The cards in a grid as wide as it is given: one column in the sidebar, more in a wider place.
/// Each card's picture is the style's own rendering of a sample (`StyleThumbnails`).
struct StyleCardGrid: View {
    @Environment(WorkspaceModel.self) private var model
    var choices: [StyleCardChoice]
    var selected: String?
    var minimumWidth: CGFloat = 200
    /// Pictures and names only (the Export pane).
    var compact = false
    var choose: (String?) -> Void
    private var thumbnails: StyleThumbnails { .shared }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: compact ? 8 : 12, alignment: .top)],
                  spacing: compact ? 8 : 14) {
            ForEach(choices) { choice in
                Button { choose(choice.name) } label: {
                    StyleCard(title: choice.title, picture: choice.picture.request.map { thumbnails.entries[$0.key] },
                              isSelected: choice.name == selected, compact: compact)
                }
                .buttonStyle(.plain)
                .id(StyleCardChoice.cardID(choice.name))
                .accessibilityLabel(Text("\(choice.title) style"))
                .accessibilityAddTraits(choice.name == selected ? .isSelected : [])
            }
        }
        .onAppear(perform: render)
        .onChange(of: choices) { render() }
        .onChange(of: model.settings.skin) { render() }
    }

    private func render() {
        thumbnails.request(choices.compactMap(\.picture.request))
    }
}

/// A style as a card: its sample, its name, its colours and the fonts it uses.
struct StyleCard: View {
    @Environment(WorkspaceModel.self) private var model
    var title: String
    /// `.some(nil)`: still being made; `nil`: the style has nothing to show.
    var picture: StyleThumbnails.Entry??
    var isSelected: Bool
    var compact = false
    /// The picture's width over its height: a page's top, or a slide (16:9).
    var aspect = StyleThumbnails.pageSize.width / StyleThumbnails.pageSize.height
    private var entry: StyleThumbnails.Entry? { picture ?? nil }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            pictureView
            HStack(spacing: 6) {
                Text(title)
                    .font(model.settings.font(compact ? 11 : 13, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.themeText : Color.themeSidebarText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !compact, let look = entry?.look { swatches(look) }
            }
            if !compact, let look = entry?.look {
                let fonts = Self.fonts(look)
                Text(fonts.line)
                    .font(model.settings.font(11))
                    .foregroundStyle(Color.themeSidebarText.opacity(0.7))
                    .lineLimit(1)
                    .help(fonts.help)
            }
        }
        .padding(compact ? 4 : 6)
        .help(compact ? entry?.look.map { "\(title): " + Self.fonts($0).help } ?? title : "")
        .background(RoundedRectangle(cornerRadius: 9).fill(isSelected ? Color.themeAccent.opacity(0.12) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 9))
    }

    private var pictureView: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 4 : 6)
        return ZStack {
            if let entry {
                Image(nsImage: entry.image).resizable().interpolation(.high)
            } else {
                Color.primary.opacity(0.06)
                if picture == nil {
                    Text("No preview").font(model.settings.font(11)).foregroundStyle(Color.themeSidebarText.opacity(0.6))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .background(entry?.look.flatMap { Self.color($0.background) } ?? .clear)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isSelected ? Color.themeAccent : Color.primary.opacity(0.14), lineWidth: isSelected ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: compact ? 12 : 15, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.themeAccent)
                    .padding(compact ? 3 : 5)
            }
        }
    }

    private func swatches(_ look: StyleLook) -> some View {
        HStack(spacing: 3) {
            ForEach(look.swatches.prefix(6), id: \.self) { hex in
                Circle()
                    .fill(Self.color(hex) ?? .clear)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
            }
        }
        .accessibilityHidden(true)
    }

    static func color(_ hex: String) -> Color? {
        guard let rgba = RGBAColor(hex: hex) else { return nil }
        return Color(.sRGB, red: Double(rgba.red) / 255, green: Double(rgba.green) / 255, blue: Double(rgba.blue) / 255,
                     opacity: Double(rgba.alpha) / 255)
    }

    /// The fonts as the page will show them: the first family of each list that is installed.
    static func fonts(_ look: StyleLook) -> (line: String, help: String) {
        let body = font(look.bodyFont), heading = font(look.headingFont), code = font(look.codeFont)
        let line = (heading == body ? [body, code] : [heading, body, code]).joined(separator: " · ")
        return (line, "Headings: \(heading). Text: \(body). Code: \(code).")
    }

    private static let installed = Set(NSFontManager.shared.availableFontFamilies.map { $0.lowercased() })

    static func font(_ list: String) -> String {
        for family in StyleLook.families(list) {
            switch family.lowercased() {
            case "-apple-system", "system-ui", "blinkmacsystemfont", "ui-sans-serif": return "SF Pro"
            case "ui-monospace": return "SF Mono"
            case "ui-serif": return "New York"
            case "serif": return "Times"
            case "sans-serif": return "Helvetica"
            case "monospace": return "Courier"
            case let name where installed.contains(name): return family
            default: continue
            }
        }
        return StyleLook.firstFamily(list)
    }
}
