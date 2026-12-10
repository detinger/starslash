import Foundation
import Testing
@testable import StarSlashCore

@Suite struct SplitPanesTests {
    typealias Split = SplitPanes<String>

    @Test func splittingShowsTheNextTabInTheNewFocusedPane() {
        let tabs = ["a", "b", "c"]
        let middle = Split.splitting("b", among: tabs)
        #expect(middle.first == "b" && middle.second == "c" && middle.focused == .second)
        #expect(middle.active == "c" && middle.other == "b")
        let last = Split.splitting("c", among: tabs)
        #expect(last.first == "c" && last.second == "b", "the last tab: the one before it")
        let single = Split.splitting("a", among: ["a"])
        #expect(single.first == "a" && single.second == nil && single.active == nil, "one tab: the new pane is empty")
        let none = Split.splitting(nil, among: ["a", "b"])
        #expect(none.first == nil && none.second == "a")
        #expect(Split.splitting(nil, among: []).items.isEmpty)
    }

    @Test func anItemShowsInOnePaneOnly() {
        let twice = Split(first: "a", second: "a", focused: .second)
        #expect(twice.first == "a" && twice.second == nil)

        var split = Split(first: "a", second: "b", focused: .first)
        // Showing what the other pane shows focuses that pane; nothing moves.
        split.show("b")
        #expect(split.first == "a" && split.second == "b" && split.focused == .second)
        // Something else goes into the focused pane.
        split.show("c")
        #expect(split.first == "a" && split.second == "c" && split.active == "c")
        split.show("a")
        #expect(split.focused == .first && split.second == "c")
        split.show(nil)
        #expect(split.first == nil && split.second == "c" && split.active == nil)
        split.focus(.second)
        #expect(split.active == "c" && split.other == nil)
        #expect(split.pane(showing: "c") == .second && split.pane(showing: "a") == nil)
    }

    @Test func closingAShownItemEndsTheSplit() {
        let split = Split(first: "a", second: "b", focused: .second)
        #expect(split.removing("x") == .unaffected)
        #expect(split.removing("b") == .unsplit(remaining: "a"))
        #expect(split.removing("a") == .unsplit(remaining: "b"))
        let half = Split(first: "a", second: nil, focused: .second)
        #expect(half.removing("a") == .unsplit(remaining: nil))
        // Closing a pane keeps its document open; the other pane's is shown alone.
        #expect(split.remaining(closing: .second) == "a")
        #expect(split.remaining(closing: .first) == "b")
        #expect(half.remaining(closing: .first) == "a", "the other pane is empty")
    }

    @Test func replacingAnItemKeepsItsPane() {
        var split = Split(first: "a", second: "b", focused: .first)
        split.replace("b", with: "b2")
        #expect(split.second == "b2" && split.focused == .first)
        split.replace("x", with: "y")
        #expect(split.items == ["a", "b2"])
        split.replace("a", with: "b2")
        #expect(split.items == ["a", "b2"], "never into both panes")
    }

    @Test func mapsToOtherItemsAndRoundTrips() throws {
        let split = Split(first: "/w/a.md", second: "/w/gone.md", focused: .second)
        let ids = split.map { $0 == "/w/gone.md" ? nil : $0.count }
        #expect(ids.first == 7 && ids.second == nil && ids.focused == .second)

        let decoded = try JSONDecoder().decode(Split.self, from: JSONEncoder().encode(split))
        #expect(decoded == split)
        let handEdited = try JSONDecoder().decode(Split.self, from: Data(#"{"first": "/a", "second": "/a"}"#.utf8))
        #expect(handEdited.first == "/a" && handEdited.second == nil && handEdited.focused == .first)
    }
}

extension WorkspaceStateTests {
    @Test func editorSplitIsKeptAndOlderFilesStillRead() throws {
        var workspace = Workspace(roots: ["/private/w"], openDocuments: ["/private/w/a.md", "/private/w/b.md"],
                                  activeDocument: "/private/w/b.md")
        workspace.split = SplitPanes(first: "/private/w/a.md", second: "/private/w/b.md", focused: .second)
        let state = WorkspaceState(workspaces: [workspace])
        #expect(try WorkspaceState.decode(state.encoded()).active.split == workspace.split)

        let mapped = state.mappingPaths { $0.replacingOccurrences(of: "/private", with: "") }
        #expect(mapped.active.split == SplitPanes(first: "/w/a.md", second: "/w/b.md", focused: .second))

        let older = "{\"version\": 1, \"activeWorkspace\": \"\(workspace.id.uuidString)\", \"workspaces\": [{\"id\": \"\(workspace.id.uuidString)\", \"roots\": [\"/w\"], \"openDocuments\": []}]}"
        #expect(try WorkspaceState.decode(Data(older.utf8)).active.split == nil)
        // Not split: nothing is written for it.
        let plain = try WorkspaceState(workspaces: [Workspace(roots: ["/w"])]).encoded()
        #expect(!String(decoding: plain, as: UTF8.self).contains("split"))
    }
}
