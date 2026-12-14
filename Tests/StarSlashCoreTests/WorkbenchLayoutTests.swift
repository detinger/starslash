import CoreGraphics
import Foundation
import Testing
@testable import StarSlashCore

@Suite struct WorkbenchLayoutTests {
    private let all = Set(WorkbenchPane.allCases)
    private let window = CGRect(x: 0, y: 0, width: 1400, height: 900)

    @Test func theStandardLayoutHasEachPaneOnce() {
        let layout = WorkbenchNode.standard()
        #expect(layout.panes == [.sidebar, .editor, .preview, .panel])
        #expect(layout.edge(of: .panel) == .bottom)
        #expect(layout.edge(of: .preview) == .trailing)
        #expect(layout.horizontalSide(of: .sidebar) == .leading)
        #expect(WorkbenchNode.standard(panel: .trailing).edge(of: .panel) == .trailing)
    }

    @Test func framesKeepTheSidebarAndPanelSizesAndShareTheRest() {
        let layout = WorkbenchNode.standard(sidebarWidth: 300, panelSize: 200, previewFraction: 0.5)
        let frames = layout.frames(in: window, showing: all, gap: 10)
        #expect(frames.panes[.sidebar] == CGRect(x: 0, y: 0, width: 300, height: 900))
        // The rest: 1400 − 300 − 10 = 1090 wide; the panel 200 high below the editor and preview.
        #expect(frames.panes[.panel] == CGRect(x: 310, y: 700, width: 1090, height: 200))
        #expect(frames.panes[.editor] == CGRect(x: 310, y: 0, width: 540, height: 690))
        #expect(frames.panes[.preview] == CGRect(x: 860, y: 0, width: 540, height: 690))
        #expect(frames.dividers.count == 3)

        // A wider window: the sidebar and panel keep their size, editor and preview grow.
        let wide = layout.frames(in: CGRect(x: 0, y: 0, width: 1800, height: 1000), showing: all, gap: 10)
        #expect(wide.panes[.sidebar]?.width == 300)
        #expect(wide.panes[.panel]?.height == 200)
        #expect(wide.panes[.editor]?.width == 740)
    }

    @Test func hiddenPanesGiveTheirRoomToTheirNeighbours() {
        let layout = WorkbenchNode.standard(sidebarWidth: 300, panelSize: 200)
        let frames = layout.frames(in: window, showing: [.editor], gap: 10)
        #expect(frames.panes == [.editor: window])
        #expect(frames.dividers.isEmpty)

        let withPanel = layout.frames(in: window, showing: [.editor, .panel], gap: 10)
        #expect(withPanel.panes[.editor] == CGRect(x: 0, y: 0, width: 1400, height: 690))
        #expect(withPanel.dividers.count == 1)
        #expect(withPanel.dividers[0].path == [.second])
    }

    @Test func sizesStayWithinTheMinimums() {
        // A stored sidebar wider than the window allows leaves the editor and preview their room.
        let layout = WorkbenchNode.standard(sidebarWidth: 5000, panelSize: 5000)
        let frames = layout.frames(in: window, showing: all, gap: 10)
        let editor = try! #require(frames.panes[.editor])
        let preview = try! #require(frames.panes[.preview])
        #expect(editor.width >= 280 && preview.width >= 240)
        #expect(editor.height >= 160)
        // A window too small for every minimum: nothing overlaps or goes negative.
        let tiny = layout.frames(in: CGRect(x: 0, y: 0, width: 300, height: 200), showing: all, gap: 10)
        for frame in tiny.panes.values { #expect(frame.width >= 0 && frame.height >= 0 && frame.maxX <= 300.5) }
    }

    @Test func aRaisedMinimumWidthHoldsTheSidebarOpen() {
        // A sidebar stored narrower than the raised minimum is laid out at it, and dragged no narrower.
        var layout = WorkbenchNode.standard(sidebarWidth: 190, panelSize: 200)
        let frames = layout.frames(in: window, showing: all, gap: 10, minimumWidths: [.sidebar: 250])
        #expect(frames.panes[.sidebar]?.width == 250)
        // Without it, the pane's own minimum (180) holds as before.
        #expect(layout.frames(in: window, showing: all, gap: 10).panes[.sidebar]?.width == 190)
        let divider = try! #require(frames.dividers.first { $0.path == [] })
        #expect(divider.firstRange.lowerBound == 250)
        layout.resize(divider, firstSize: 200)
        #expect(layout.frames(in: window, showing: all, gap: 10, minimumWidths: [.sidebar: 250])
            .panes[.sidebar]?.width == 250)
        // It is a width: one above the other, the sidebar's height minimum is its own.
        let stacked = WorkbenchNode.split(.init(.vertical, .pane(.sidebar), .pane(.editor), fixedSize: 50))
        #expect(stacked.frames(in: window, showing: [.sidebar, .editor], gap: 10,
                               minimumWidths: [.sidebar: 250]).panes[.sidebar]?.height == 120)
    }

    @Test func draggingADividerSetsTheRightValue() {
        var layout = WorkbenchNode.standard(sidebarWidth: 300, panelSize: 200, previewFraction: 0.5)
        let frames = layout.frames(in: window, showing: all, gap: 10)
        let sidebar = try! #require(frames.dividers.first { $0.path == [] })
        #expect(sidebar.sizing == .firstFixed)
        layout.resize(sidebar, firstSize: 340)
        let panel = try! #require(frames.dividers.first { $0.path == [.second] })
        #expect(panel.sizing == .secondFixed)
        layout.resize(panel, firstSize: 590)  // the editor 590 high leaves the panel 1090? no: room − 590
        let preview = try! #require(frames.dividers.first { $0.path == [.second, .first] })
        #expect(preview.sizing == .fraction)
        layout.resize(preview, firstSize: 100)  // below the editor's minimum: kept at 280

        let after = layout.frames(in: window, showing: all, gap: 10)
        #expect(after.panes[.sidebar]?.width == 340)
        #expect(after.panes[.panel]?.height == CGFloat(panel.room - 590))
        #expect(after.panes[.editor]?.width == 280)
    }

    @Test func movingPanes() {
        let layout = WorkbenchNode.standard()
        // The panel beside the editor and preview, the sidebar keeping its full height.
        let beside = layout.docking(.panel, beside: .group(.editor, without: .sidebar), at: .trailing)
        #expect(beside.edge(of: .panel) == .trailing)
        #expect(beside.horizontalSide(of: .sidebar) == .leading)
        #expect(beside.panes == [.sidebar, .editor, .preview, .panel])

        // The sidebar to the other side of the window.
        let right = layout.docking(.sidebar, beside: .window, at: .trailing)
        #expect(right.horizontalSide(of: .sidebar) == .trailing)
        #expect(right.panes.last == .sidebar)

        // The preview below the editor.
        let below = layout.docking(.preview, beside: .pane(.editor), at: .bottom)
        #expect(below.edge(of: .preview) == .bottom)
        #expect(below.edge(of: .editor) == .top)

        // Swapping keeps the shape.
        let swapped = layout.swapping(.sidebar, .panel)
        #expect(swapped.panes == [.panel, .editor, .preview, .sidebar])
        #expect(swapped.swapping(.sidebar, .panel) == layout)

        // Every move keeps each pane once.
        for moved in [beside, right, below, swapped] {
            #expect(moved.panes.sorted { $0.rawValue < $1.rawValue } == WorkbenchPane.allCases.sorted { $0.rawValue < $1.rawValue })
        }
        // Beside itself: nothing changes.
        #expect(layout.docking(.editor, beside: .pane(.editor), at: .leading) == layout)
    }

    @Test func dropsFromThePointer() {
        let layout = WorkbenchNode.standard(sidebarWidth: 300, panelSize: 200)
        let frames = layout.frames(in: window, showing: all, gap: 10).panes
        func drop(_ pane: WorkbenchPane, _ x: CGFloat, _ y: CGFloat) -> WorkbenchDrop? {
            WorkbenchNode.drop(of: pane, at: CGPoint(x: x, y: y), frames: frames, bounds: window)
        }
        // The middle of the editor swaps; its right third docks beside it.
        #expect(drop(.panel, 580, 350) == .swap(.editor))
        #expect(drop(.panel, 830, 350) == .dock(.pane(.editor), .trailing))
        #expect(drop(.panel, 580, 650) == .dock(.pane(.editor), .bottom))
        // Near the window's edge: along that edge.
        #expect(drop(.panel, 1390, 450) == .dock(.window, .trailing))
        #expect(drop(.sidebar, 700, 895) == .dock(.window, .bottom))
        // Over itself, or outside: nothing.
        #expect(drop(.editor, 580, 350) == nil)
        #expect(drop(.editor, 2000, 350) == nil)

        let moved = layout.applying(.dock(.window, .bottom), moving: .panel)
        #expect(moved.edge(of: .panel) == .bottom)
        #expect(moved.path(of: .panel) == [.second])
    }

    @Test func storedTreesAreRepaired() throws {
        // A pane twice and one missing (a hand edit, or a pane added later).
        let broken = WorkbenchNode.split(.init(.horizontal, .pane(.editor), .split(.init(.vertical, .pane(.editor), .pane(.panel), fraction: 7))))
        let repaired = broken.normalized()
        #expect(Set(repaired.panes) == Set(WorkbenchPane.allCases))
        #expect(repaired.panes.count == 4)
        #expect(repaired.horizontalSide(of: .sidebar) == .leading)
        #expect(repaired.edge(of: .preview) == .trailing)

        let arrangement = WorkbenchArrangement(layout: .standard(panel: .trailing), hidden: [.editor, .preview],
                                               sidebarView: "outline", panelView: "terminal")
        #expect(arrangement.hidden == [.preview])
        let data = try JSONEncoder().encode(arrangement)
        #expect(try JSONDecoder().decode(WorkbenchArrangement.self, from: data) == arrangement)
        let named = NamedArrangement(name: "Slides", arrangement: arrangement)
        #expect(try JSONDecoder().decode(NamedArrangement.self, from: JSONEncoder().encode(named)) == named)
    }

    @Test func theFourDefaultArrangements() {
        let defaults = NamedArrangement.defaults(on: .standard(), agentPanel: .trailing)
        #expect(defaults.map(\.name) == ["Writing", "Research", "Publishing", "Agent"])
        #expect(defaults[0].arrangement.hidden == [.sidebar, .preview, .panel])
        #expect(defaults[2].arrangement.sidebarView == "outline")
        #expect(defaults[3].arrangement.layout.edge(of: .panel) == .trailing)
        #expect(defaults[3].arrangement.hidden == [.preview])
        let below = NamedArrangement.defaults(on: .standard(), agentPanel: .bottom)
        #expect(below[3].arrangement.layout == WorkbenchNode.standard())
    }
}
