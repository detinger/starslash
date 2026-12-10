import StarSlashCore
import SwiftUI

/// The Settings tab (⌘, or the gear in the activity bar): every setting on one scrolling page,
/// General, then Keyboard Shortcuts, then Agents, with a search field that keeps only the
/// sections that match, as in VS Code. Like a macOS settings window it uses system fonts and
/// control sizes and does not follow the app zoom (a zoomed page with unzoomed controls is why
/// Settings once moved to its own window).
struct SettingsPage: View {
    @Environment(WorkspaceModel.self) private var model
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        let search = SettingsSearch(model.settingsQuery)
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    TextField("Search settings", text: $model.settingsQuery, prompt: Text("Search settings"))
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .frame(maxWidth: 320)
                        .onExitCommand { model.settingsQuery = "" }
                    Spacer()
                    if search.isEmpty {
                        ForEach(SettingsGroup.allCases) { group in
                            Button(group.title) { withAnimation { proxy.scrollTo(group, anchor: .top) } }
                                .buttonStyle(.link)
                        }
                    }
                    Button { model.openSettingsFile() } label: { Image(systemName: "curlybraces") }
                        .buttonStyle(.borderless)
                        .help("Open \(SettingsFile.fileName)")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                Divider()
                if let change = model.agentChanges.last {
                    // The last change an agent made (`starslash mcp`), until it is undone.
                    HStack(spacing: 10) {
                        Image(systemName: "wand.and.sparkles").foregroundStyle(Color.themeAccent)
                        Text("\(change.who) \(change.summary).").lineLimit(2)
                        Text(change.date, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Undo") { model.undoAgentChange() }
                            .help(model.agentChanges.count > 1
                                  ? "Takes this change back; \(model.agentChanges.count - 1) earlier ones can be undone after it"
                                  : "Takes this change back")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    Divider()
                }
                GeometryReader { geometry in
                    Form {
                        SettingsGroupHeading(group: .general)
                        GeneralSettings()
                        SettingsGroupHeading(group: .keyboard)
                        KeyboardSettings()
                        SettingsGroupHeading(group: .agents)
                        AgentSettings()
                    }
                    .formStyle(.grouped)
                    // The card's background shows through; rows keep the system fill.
                    .scrollContentBackground(.hidden)
                    // A readable column in a wide editor, as the editor's own text is.
                    .contentMargins(.horizontal, max(0, (geometry.size.width - 760) / 2), for: .scrollContent)
                }
            }
            .onAppear { jump(with: proxy) }
            .onChange(of: model.settingsJump) { jump(with: proxy) }
        }
        .environment(\.settingsSearch, search)
        .toggleStyle(.switch)
        .font(.body)
        .controlSize(.regular)
        .foregroundStyle(Color.themeText)
        .tint(Color.themeAccent)
    }

    private func jump(with proxy: ScrollViewProxy) {
        guard let group = model.settingsJump else { return }
        model.settingsJump = nil
        // After the page (and its headings, back from a search) is laid out.
        DispatchQueue.main.async { proxy.scrollTo(group, anchor: .top) }
    }
}

/// The page's three parts; the buttons beside the search field scroll to them.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case general, keyboard, agents
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .keyboard: "Keyboard Shortcuts"
        case .agents: "Agents"
        }
    }
}

/// A part's title over its sections; not shown while searching, when sections stand alone.
private struct SettingsGroupHeading: View {
    @Environment(\.settingsSearch) private var search
    let group: SettingsGroup

    var body: some View {
        if search.isEmpty {
            Section {
            } header: {
                Text(group.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.themeText)
                    .padding(.top, group == .general ? 0 : 24)
                    .padding(.bottom, 6)
            }
            .id(group)
        }
    }
}

/// The search field's words: a section shows when each word is in its title or its terms (the
/// names, keys and descriptions of its settings), ignoring case and accents.
struct SettingsSearch: Equatable {
    let words: [String]

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isEmpty: Bool { words.isEmpty }

    func matches(_ texts: [String]) -> Bool {
        guard !isEmpty else { return true }
        let haystack = texts.joined(separator: " ")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    func matches(_ title: String, _ terms: [String]) -> Bool { matches([title] + terms) }
}

extension EnvironmentValues {
    @Entry var settingsSearch = SettingsSearch("")
}

/// A section of the Settings tab, hidden when the search does not match it. `catalog` adds the
/// names, keys and descriptions of that `SettingsCatalog` section's settings to its terms.
struct SettingsSection<Content: View, Footer: View>: View {
    @Environment(\.settingsSearch) private var search
    let title: String
    let terms: [String]
    let content: Content
    let footer: Footer

    init(_ title: String, terms: [String] = [], catalog: String? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.terms = terms + (catalog.map(Self.catalogTerms) ?? [])
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        if search.matches(title, terms) {
            Section {
                content
            } header: {
                Text(title)
            } footer: {
                // Grouped forms put footers at the trailing edge; a wide page reads better from the left.
                footer
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static func catalogTerms(_ section: String) -> [String] {
        SettingsCatalog.all.filter { $0.section == section }.flatMap { [$0.title, $0.key, $0.summary] }
    }
}

extension SettingsSection where Footer == EmptyView {
    init(_ title: String, terms: [String] = [], catalog: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, terms: terms, catalog: catalog, content: content) { EmptyView() }
    }
}
