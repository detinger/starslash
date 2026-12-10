import Foundation
import Testing
@testable import StarSlashCore

@Suite struct WorkspaceStateTests {
    typealias Workspace = WorkspaceState.Workspace

    @Test func migratesTheFormerSingleWorkspace() {
        let state = WorkspaceState.migrated(roots: ["/w/notes", "/w/book"], openDocuments: ["/w/notes/a.md", "/x/b.md"],
                                            activeDocument: "/x/b.md")
        #expect(state.workspaces.count == 1)
        #expect(state.active.roots == ["/w/notes", "/w/book"])
        #expect(state.active.openDocuments == ["/w/notes/a.md", "/x/b.md"])
        #expect(state.active.activeDocument == "/x/b.md")
        #expect(state.active.title == "notes + 1")
        #expect(WorkspaceState.migrated(roots: [], openDocuments: [], activeDocument: nil).active.title == "No Folder")
    }

    @Test func neverEmptyAndActiveAlwaysExists() {
        let empty = WorkspaceState()
        #expect(empty.workspaces.count == 1 && empty.activeWorkspace == empty.workspaces[0].id)
        let a = Workspace(roots: ["/a"]), b = Workspace(roots: ["/b"])
        let stale = WorkspaceState(workspaces: [a, b], activeWorkspace: UUID())
        #expect(stale.activeWorkspace == a.id)
    }

    @Test func ownerIsTheDeepestFolderAndTheActiveOneOnATie() {
        let repo = Workspace(roots: ["/w/repo"])
        let nested = Workspace(roots: ["/w/repo/wt"])          // a worktree inside the main one
        let sibling = Workspace(roots: ["/w/repo-2", "/w/shared"])
        let alsoShared = Workspace(roots: ["/w/shared"])
        var state = WorkspaceState(workspaces: [repo, nested, sibling, alsoShared], activeWorkspace: repo.id)
        #expect(state.owner(of: "/w/repo/a.md") == repo.id)
        #expect(state.owner(of: "/w/repo/wt/a.md") == nested.id)
        #expect(state.owner(of: "/w/repo-2/a.md") == sibling.id, "a name prefix is not a folder")
        #expect(state.owner(of: "/w/shared/x.md") == sibling.id, "first one when neither is active")
        state.activeWorkspace = alsoShared.id
        #expect(state.owner(of: "/w/shared/x.md") == alsoShared.id)
        #expect(state.owner(of: "/elsewhere/a.md") == nil)
        #expect(state.owner(of: "/w/repo") == repo.id)
    }

    @Test func sameFileNameInTwoWorktreesBelongsToEach() {
        let main = Workspace(roots: ["/w/repo"]), linked = Workspace(roots: ["/w/repo.worktrees/feature"])
        let state = WorkspaceState(workspaces: [main, linked], activeWorkspace: main.id)
        #expect(state.owner(of: "/w/repo/README.md") == main.id)
        #expect(state.owner(of: "/w/repo.worktrees/feature/README.md") == linked.id)
    }

    @Test func removeKeepsOneAndMovesTheActiveOne() {
        let a = Workspace(roots: ["/a"]), b = Workspace(roots: ["/b"]), c = Workspace(roots: ["/c"])
        var state = WorkspaceState(workspaces: [a, b, c], activeWorkspace: b.id)
        #expect(state.neighbour(1) == c.id && state.neighbour(-1) == a.id && state.neighbour(2) == a.id)
        let removedB = state.remove(b.id)
        #expect(removedB && state.activeWorkspace == c.id)
        let removedC = state.remove(c.id)
        #expect(removedC && state.activeWorkspace == a.id)
        let removedA = state.remove(a.id)
        #expect(!removedA, "the last workspace stays")
        #expect(state.workspaces == [a])
        #expect(state.neighbour(1) == a.id)
    }

    @Test func fileRoundTripAndRefusals() throws {
        let a = Workspace(roots: ["/w/a b é"], openDocuments: ["/w/a b é/x.md"], activeDocument: "/w/a b é/x.md",
                          searchQuery: "todo")
        let state = WorkspaceState(workspaces: [a, Workspace(roots: ["/w/b"])], activeWorkspace: a.id)
        let data = try state.encoded()
        #expect(try WorkspaceState.decode(data) == state)
        #expect(String(decoding: data, as: UTF8.self).contains("\"version\" : 1"))

        #expect(throws: (any Error).self) { try WorkspaceState.decode(Data("{\"version\": 2, \"workspaces\": []}".utf8)) }
        #expect(throws: (any Error).self) { try WorkspaceState.decode(Data("not json".utf8)) }
        // A hand edit that empties the list is repaired, not refused.
        let repaired = try WorkspaceState.decode(Data("{\"version\": 1, \"workspaces\": [], \"activeWorkspace\": \"\(UUID().uuidString)\"}".utf8))
        #expect(repaired.workspaces.count == 1 && repaired.activeWorkspace == repaired.workspaces[0].id)
    }

    @Test func unreadableStoreIsSetAsideNotOverwritten() throws {
        let temp = try TemporaryDirectory()
        let url = temp.url.appendingPathComponent(WorkspaceState.fileName)
        #expect(WorkspaceState.load(from: url).state == nil && WorkspaceState.load(from: url).problem == nil)

        let state = WorkspaceState(workspaces: [Workspace(roots: ["/w"])])
        try state.save(to: url)
        #expect(WorkspaceState.load(from: url).state == state)

        try Data("{ broken".utf8).write(to: url)
        let result = WorkspaceState.load(from: url)
        #expect(result.state == nil && result.problem != nil && !result.mustNotSave)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: temp.url.path).filter { $0.hasPrefix("workspaces.json.unreadable-") }
        #expect(kept.count == 1)
        #expect(try String(contentsOf: temp.url.appendingPathComponent(kept[0]), encoding: .utf8) == "{ broken")
    }

    @Test func switcherListsWorkspacesThenWorktreesWithoutOne() {
        let main = Workspace(roots: ["/w/repo"])
        let notes = Workspace(roots: ["/w/notes", "/w/repo"])
        let linked = Workspace(roots: ["/w/wt-a"])
        let state = WorkspaceState(workspaces: [main, notes, linked], activeWorkspace: linked.id)
        let oid = "d509de39001798ed9b468dbe413795c9532471c9"
        func worktree(_ path: String, branch: String? = nil, detached: Bool = false, locked: String? = nil,
                      prunable: Bool = false, bare: Bool = false) -> GitWorktrees.Worktree {
            var w = GitWorktrees.Worktree(url: URL(fileURLWithPath: path), head: oid, branch: branch)
            w.isDetached = detached; w.lockReason = locked; w.isBare = bare
            w.prunableReason = prunable ? "gone" : nil
            return w
        }
        let found = [
            worktree("/private/w/repo", branch: "main"), worktree("/private/w/wt-a", branch: "feature/a"),
            worktree("/private/w/wt-b", detached: true), worktree("/private/w/wt-c", branch: "c", locked: "usb"),
            worktree("/private/w/gone", branch: "gone", prunable: true), worktree("/private/w/bare.git", bare: true),
            worktree("/private/w/repo", branch: "main"),  // listed again from another folder of the repository
        ]
        let entries = WorkspaceSwitcher.entries(state, worktrees: found) { $0.hasPrefix("/private") ? $0 : "/private" + $0 }
        #expect(entries.map(\.title) == ["repo", "notes + 1", "wt-a", "wt-b", "wt-c"])
        #expect(entries.map(\.branch) == ["main", nil, "feature/a", "detached at d509de3", "c"])
        #expect(entries.map(\.isActive) == [false, false, true, false, false])
        #expect(entries[3].target == .worktree("/private/w/wt-b"))
        #expect(entries[4].lockReason == "usb")
        #expect(entries[0].target == .workspace(main.id))
    }
}

extension WorkspaceStateTests {
    @Test func mapsEveryStoredPath() {
        let state = WorkspaceState(workspaces: [Workspace(roots: ["/private/tmp/a"], openDocuments: ["/private/tmp/a/x.md"],
                                                          activeDocument: "/private/tmp/a/x.md")])
        let mapped = state.mappingPaths { $0.replacingOccurrences(of: "/private", with: "") }
        #expect(mapped.active.roots == ["/tmp/a"])
        #expect(mapped.active.openDocuments == ["/tmp/a/x.md"] && mapped.active.activeDocument == "/tmp/a/x.md")
        #expect(mapped.activeWorkspace == state.activeWorkspace)
    }
}

extension WorkspaceStateTests {
    @Test func marksWorkspacesWhoseFoldersAreGone() {
        let here = Workspace(roots: ["/w/here"]), gone = Workspace(roots: ["/w/gone"]), empty = Workspace()
        let state = WorkspaceState(workspaces: [here, gone, empty])
        let entries = WorkspaceSwitcher.entries(state, worktrees: [], canonical: { $0 }, exists: { $0 == "/w/here" })
        #expect(entries.map(\.isAvailable) == [true, false, true])
    }

    @Test func terminalsAreKeptAndOlderFilesStillRead() throws {
        var workspace = Workspace(roots: ["/w"])
        workspace.terminals = [.init(title: "zsh", directory: "/w/sub dir")]
        let state = WorkspaceState(workspaces: [workspace])
        #expect(try WorkspaceState.decode(state.encoded()).active.terminals == workspace.terminals)
        let older = "{\"version\": 1, \"activeWorkspace\": \"\(workspace.id.uuidString)\", \"workspaces\": [{\"id\": \"\(workspace.id.uuidString)\", \"roots\": [\"/w\"], \"openDocuments\": []}]}"
        #expect(try WorkspaceState.decode(Data(older.utf8)).active.terminals == nil)
    }
}

extension WorkspaceStateTests {
    @Test func terminalRecordsKeepTheProfileAndDropSpinners() throws {
        typealias Record = WorkspaceState.TerminalRecord
        #expect(Record.cleanTitle("⠙ Summarize this slowly | x") == "Summarize this slowly | x")
        #expect(Record.cleanTitle("✳ Claude Code") == "Claude Code")
        #expect(Record.cleanTitle("~/Developer/notes") == "~/Developer/notes")
        #expect(Record.cleanTitle("⠙") == "⠙", "a title of glyphs only is kept rather than emptied")
        #expect(Record.cleanTitle("Codex: ⠋ thinking") == "Codex: ⠋ thinking", "only leading glyphs go")
        var workspace = Workspace(roots: ["/w"])
        workspace.terminals = [Record(title: "⠹ Codex", directory: "/w", profile: "codex")]
        let decoded = try WorkspaceState.decode(WorkspaceState(workspaces: [workspace]).encoded())
        #expect(decoded.active.terminals == [Record(title: "Codex", directory: "/w", profile: "codex")])
    }
}

extension WorkspaceStateTests {
    /// A terminal that was an editor tab says so; a panel terminal writes nothing new, so files
    /// stay readable by earlier builds and earlier files read as panel terminals.
    @Test func terminalRecordsRememberEditorTabs() throws {
        typealias Record = WorkspaceState.TerminalRecord
        var workspace = Workspace(roots: ["/w"])
        workspace.terminals = [Record(title: "zsh", directory: "/w"), Record(title: "zsh", directory: "/w/a", editor: true)]
        let data = try WorkspaceState(workspaces: [workspace]).encoded()
        let decoded = try WorkspaceState.decode(data)
        #expect(decoded.active.terminals?.map(\.editor) == [nil, true])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.components(separatedBy: "\"editor\"").count == 2, "only the editor tab's record has the key")
        let older = "{\"version\": 1, \"activeWorkspace\": \"\(workspace.id.uuidString)\", \"workspaces\": [{\"id\": \"\(workspace.id.uuidString)\", \"roots\": [\"/w\"], \"openDocuments\": [], \"terminals\": [{\"title\": \"zsh\", \"directory\": \"/w\"}]}]}"
        #expect(try WorkspaceState.decode(Data(older.utf8)).active.terminals?.first?.editor == nil)
    }
}
