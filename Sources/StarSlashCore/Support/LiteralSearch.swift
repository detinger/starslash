import Foundation

/// Exact search on UTF-16 code units in linear time (Knuth–Morris–Pratt), with the matches
/// `NSString.range(of:options: .literal)` finds. That one is quadratic at worst: 10 KB of a
/// repeated character in 2 MB of it takes half a minute, and an agent's edit (`edit_document`,
/// up to 900 KB of old text) is searched for on the main thread.
public enum LiteralSearch {
    /// Start offsets (UTF-16) of the first `limit` occurrences of `needle` in `haystack`,
    /// overlapping ones included, in order.
    public static func occurrences(of needle: [UInt16], in haystack: [UInt16], limit: Int = .max) -> [Int] {
        guard !needle.isEmpty, needle.count <= haystack.count, limit > 0 else { return [] }
        return needle.withUnsafeBufferPointer { needle in
            haystack.withUnsafeBufferPointer { haystack in
                // failure[i]: length of the longest proper prefix of needle[...i] that is also its suffix.
                var failure = [Int](repeating: 0, count: needle.count)
                var k = 0
                for i in 1..<max(needle.count, 1) {
                    while k > 0, needle[i] != needle[k] { k = failure[k - 1] }
                    if needle[i] == needle[k] { k += 1 }
                    failure[i] = k
                }
                var found: [Int] = []
                k = 0
                for i in 0..<haystack.count {
                    let unit = haystack[i]
                    while k > 0, unit != needle[k] { k = failure[k - 1] }
                    if unit == needle[k] { k += 1 }
                    if k == needle.count {
                        found.append(i - k + 1)
                        if found.count == limit { break }
                        k = failure[k - 1]
                    }
                }
                return found
            }
        }
    }

    /// The same for a string in an `NSString` (an editor's text), copied out once.
    public static func occurrences(of needle: String, in haystack: NSString, limit: Int = .max) -> [Int] {
        guard haystack.length > 0 else { return [] }
        var units = [UInt16](repeating: 0, count: haystack.length)
        units.withUnsafeMutableBufferPointer { buffer in
            haystack.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: haystack.length))
        }
        return occurrences(of: Array(needle.utf16), in: units, limit: limit)
    }
}
