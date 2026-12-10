import Foundation
import Testing
@testable import StarSlashCore

@Suite struct LineStartsTests {
    @Test func breaksOfEveryKind() {
        #expect(LineStarts("a\nb" as NSString).offsets == [0, 2])
        #expect(LineStarts("a\r\nb" as NSString).offsets == [0, 3])
        #expect(LineStarts("a\rb" as NSString).offsets == [0, 2])
        #expect(LineStarts("a\r\rb" as NSString).offsets == [0, 2, 3])
        #expect(LineStarts("a\n\nb" as NSString).offsets == [0, 2, 3])
    }

    @Test func emptyAndTrailingLines() {
        #expect(LineStarts("" as NSString).offsets == [0])
        #expect(LineStarts("a\n" as NSString).offsets == [0, 2])
        #expect(LineStarts("a\r\n" as NSString).count == 2)
    }

    @Test func linesOfOffsets() {
        let starts = LineStarts("one\ntwo\r\nthree" as NSString)
        #expect(starts.line(containing: 0) == 0)
        #expect(starts.line(containing: 3) == 0)  // the break belongs to its line
        #expect(starts.line(containing: 4) == 1)
        #expect(starts.line(containing: 9) == 2)
        #expect(starts.line(containing: 14) == 2)
        #expect(starts.isLineStart(4))
        #expect(!starts.isLineStart(5))
    }

    @Test func aBreakAcrossChunks() {
        // `\r` ends one 4096-character chunk and `\n` starts the next.
        let text = String(repeating: "x", count: 4095) + "\r\n" + "y"
        let starts = LineStarts(text as NSString)
        #expect(starts.offsets == [0, 4097])
        // Long texts and surrogate pairs count in UTF-16.
        #expect(LineStarts("😀\nb" as NSString).offsets == [0, 3])
    }
}
