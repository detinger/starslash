import AppKit
import StarSlashCore
import SwiftUI

/// The themes a Marp deck can name here (ADR 0009), for the theme cards in Preview Style and the
/// Export pane: the workspace folders' own, the style library's (`MarpStyleThemes`) and Marp's.
struct DeckThemeSet: Equatable {
    var choices: [MarpThemes.Choice] = []
    /// Every theme's CSS, as a deck is rendered with it (`MarpThemes.css(in:library:)`).
    var css: [String] = []
    /// Theme name → what its picture is kept under (`DeckThumbnails`): the name and its CSS.
    var keys: [String: String] = [:]

    /// Reads the themes; call off the main actor.
    nonisolated static func load(roots: [URL], library: StyleLibrary?) -> DeckThemeSet {
        let fromLibrary = library.map(MarpStyleThemes.themes(in:)) ?? []
        let fromFolders = MarpThemes.css(in: roots)
        let css = fromLibrary.map(\.css) + fromFolders
        // The last CSS of a name is the one Marp uses.
        var own: [String: String] = [:]
        for text in css {
            if let name = MarpThemes.declaredName(in: text) { own[name] = text }
        }
        let choices = MarpThemes.choices(library: fromLibrary, folders: fromFolders)
        var keys: [String: String] = [:]
        for choice in choices {
            keys[choice.name] = choice.name + "|" + String((own[choice.name] ?? "").hashValue)
        }
        return DeckThemeSet(choices: choices, css: css, keys: keys)
    }
}

extension WorkspaceModel {
    /// The theme the active deck names (`theme:`), "default" when it names none, nil when the
    /// active document is not a deck.
    var activeDeckTheme: String? {
        guard let session = activeSession,
              let frontMatter = frontMatters[session.id] ?? FrontMatter.split(session.text).0, frontMatter.isMarp else { return nil }
        let theme = frontMatter.value(for: "theme")?.trimmingCharacters(in: .whitespaces) ?? ""
        return theme.isEmpty ? "default" : theme
    }

    /// Reads the deck themes again (the workspace folders or a theme file changed, or the cards
    /// appeared).
    func reloadDeckThemes() {
        let roots = roots, library = styleLibrary
        Task {
            let set = await Task.detached(priority: .utility) { DeckThemeSet.load(roots: roots, library: library) }.value
            if set != deckThemes { deckThemes = set }
        }
    }

    /// Writes `theme: name` into the active deck's front matter, through its editor as one undo
    /// step, so the preview, every export and other Marp tools agree on it.
    func setDeckTheme(_ name: String) {
        guard let session = activeSession, activeDeckTheme != nil else { NSSound.beep(); return }
        // The text as it is now: the cached front matter waits for the preview's next render.
        let named = FrontMatter.split(session.text).0?.value(for: "theme")
        guard named?.trimmingCharacters(in: .whitespaces) != name else { return }
        let changed = editors.format(in: session) { text, selection in
            FrontMatter.setting("theme", to: name, in: text, selection: selection)
        }
        if changed {
            showStatusNote("The deck’s theme is now “\(name)” (theme: in its front matter; ⌘Z undoes it).")
        } else {
            showStatusNote("The theme couldn’t be written into this deck’s front matter: write theme: \(name) in it.")
        }
    }

    /// File ▸ New Slide Deck…: asks for a name (where New File puts files), then creates a short
    /// deck that shows how one is written, in the library's default style as its theme when the
    /// library has it, else Marp's default.
    func beginNewSlideDeck() {
        let preferred = StyleLibrary.defaultStyleName()
        let theme = deckThemes.choices.contains { $0.name == preferred } ? preferred : "default"
        let starter = MarpStarter.deck(theme: theme)
        guard let folder = newItemFolder else {
            newFileWithSavePanel(starter: starter, name: "Slides.md")
            return
        }
        newItemRequest = NewItemRequest(folder: folder, isFolder: false,
                                        name: FileNaming.availableName("Slides.md", in: folder), starter: starter)
    }

    /// A new file's bytes from `starter` (nil: empty), its placeholders filled for `fileName`.
    nonisolated static func starterContents(_ starter: String?, fileName: String) -> Data {
        guard let starter else { return Data() }
        return Data(DocumentTemplates.fill(starter, title: (fileName as NSString).deletingPathExtension, date: Date()).utf8)
    }

    /// The style of a deck's Word handout: its theme's when that is a library style (a deck in
    /// `latte` gets a latte handout), else nil (the note's `mdx-style:` or the library's default).
    func handoutStyleName(theme: String?) -> String? {
        guard let theme, let style = styleLibrary?.style(named: theme), style.referenceDocx != nil else { return nil }
        return style.name
    }
}

extension ExportFormat {
    /// What the format writes for a Marp deck.
    var deckDisplayName: String {
        switch self {
        case .pdf: "Slides as PDF"
        case .html: "Slides as HTML"
        case .docx: "Handout (Word)"
        }
    }
}

/// The deck themes as cards, each with a slide in that theme; choosing one writes it into the
/// active deck.
struct DeckThemeGrid: View {
    @Environment(WorkspaceModel.self) private var model
    var minimumWidth: CGFloat = 200
    var compact = false
    private var thumbnails: DeckThumbnails { .shared }

    var body: some View {
        let set = model.deckThemes
        let selected = model.activeDeckTheme
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: compact ? 8 : 12, alignment: .top)],
                  spacing: compact ? 8 : 14) {
            ForEach(set.choices) { choice in
                Button { model.setDeckTheme(choice.name) } label: {
                    StyleCard(title: choice.name, picture: thumbnails.picture(set.keys[choice.name]),
                              isSelected: choice.name == selected, compact: compact, aspect: 16 / 9)
                }
                .buttonStyle(.plain)
                .id(StyleCardChoice.cardID(choice.name))
                .help(Self.origin(choice))
                .accessibilityLabel(Text("\(choice.name) theme"))
                .accessibilityAddTraits(choice.name == selected ? .isSelected : [])
            }
        }
        .onAppear {
            model.reloadDeckThemes()
            thumbnails.request(set)
        }
        .onChange(of: set) { thumbnails.request(set) }
    }

    static func origin(_ choice: MarpThemes.Choice) -> String {
        switch choice.source {
        case .folder: "\(choice.name): this folder’s own theme (.starslash/marp-themes or .vscode/settings.json)"
        case .library: "\(choice.name): the \(choice.name) export style, as slides"
        case .marp: "\(choice.name): one of Marp’s own themes"
        }
    }
}
