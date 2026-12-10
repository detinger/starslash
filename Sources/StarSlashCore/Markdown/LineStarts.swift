import Foundation

/// Where each line of a text starts, as UTF-16 offsets (`NSString` indexes), for the editor's line
/// numbers. Lines end at `\n`, `\r\n` or `\r`, as editors count them; a text that ends with a
/// line break has an empty last line, and an empty text has one line.
public struct LineStarts: Sendable, Equatable {
    public private(set) var offsets: [Int]

    public init(_ text: NSString) {
        var offsets = [0]
        let length = text.length
        var chunk = [unichar](repeating: 0, count: 4096)
        var position = 0
        var afterReturn = false
        while position < length {
            let count = min(chunk.count, length - position)
            text.getCharacters(&chunk, range: NSRange(location: position, length: count))
            for index in 0..<count {
                switch chunk[index] {
                case 0x0A:
                    // `\r\n` is one break: the line starts after the `\n`, not between the two.
                    if afterReturn { offsets[offsets.count - 1] += 1 } else { offsets.append(position + index + 1) }
                    afterReturn = false
                case 0x0D:
                    offsets.append(position + index + 1)
                    afterReturn = true
                default:
                    afterReturn = false
                }
            }
            position += count
        }
        self.offsets = offsets
    }

    public var count: Int { offsets.count }

    /// The line (from 0) that the character at `offset` is on.
    public func line(containing offset: Int) -> Int {
        var low = 0, high = offsets.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if offsets[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Whether a line starts at `offset` (a paragraph can also start after U+2029, inside a line).
    public func isLineStart(_ offset: Int) -> Bool {
        offsets[line(containing: offset)] == offset
    }
}
