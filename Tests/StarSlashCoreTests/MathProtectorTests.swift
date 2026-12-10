import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MathProtectorTests {
    private func protect(_ source: String) -> (String, MathProtector) {
        var protector = MathProtector()
        let out = protector.protect(source[...])
        return (out, protector)
    }

    @Test func inlineMathIsTokenised() {
        let (out, p) = protect("Sum $a_1 + b_1$ and $x^2$.")
        #expect(p.spans.map(\.tex) == ["a_1 + b_1", "x^2"])
        #expect(p.spans.allSatisfy { !$0.display })
        #expect(out == "Sum \(MathProtector.token(0)) and \(MathProtector.token(1)).")
        #expect(!out.contains("$"))
    }

    @Test func displayMath() {
        let (out, p) = protect("$$E = mc^2$$")
        #expect(p.spans.count == 1)
        #expect(p.spans.first?.display == true)
        #expect(p.spans.first?.tex == "E = mc^2")
        #expect(out == MathProtector.token(0))
    }

    @Test func escapedDollarIsLiteral() {
        let (out, p) = protect(#"Costs \$5 and \$6 today, \$x\$."#)
        #expect(p.spans.isEmpty)
        #expect(out == #"Costs \$5 and \$6 today, \$x\$."#)
    }

    @Test func escapedBackslashBeforeMathStillOpensMath() {
        // `\\` is a literal backslash; the following `$x$` is math (as in Pandoc).
        let (_, p) = protect(#"path\\$x$"#)
        #expect(p.spans.map(\.tex) == ["x"])
    }

    @Test(arguments: [
        "$5 and $6",
        "between $ 5 and 6 $",
        "$x $ is not math",
        "$x$5 is not math",
        "a lone $ sign",
        "$$",
        "$$ $$",
        "$a\n\nb$",
    ])
    func notMath(_ source: String) {
        let (out, p) = protect(source)
        #expect(p.spans.isEmpty)
        #expect(out == source)
    }

    @Test func codeSpansAreUntouched() {
        let (out, p) = protect("Use `$x$` or ``a $b$ c`` but $y$.")
        #expect(p.spans.map(\.tex) == ["y"])
        #expect(out.hasPrefix("Use `$x$` or ``a $b$ c`` but "))
    }

    @Test func unclosedBacktickDoesNotHideMath() {
        let (_, p) = protect("a ` b $x$")
        #expect(p.spans.map(\.tex) == ["x"])
    }

    @Test func fencedCodeIsUntouched() {
        let source = """
        ```bash
        echo "$HOME" $x$
        ```
        ~~~
        $y$
        ~~~
        $z$
        """
        let (out, p) = protect(source)
        #expect(p.spans.map(\.tex) == ["z"])
        #expect(out.contains(#"echo "$HOME" $x$"#))
        #expect(out.contains("\n$y$\n"))
    }

    @Test func fenceWithInfoStringDoesNotCloseFence() {
        // Inside a ``` block, "```python" is content, not a closing fence (CommonMark).
        let source = "```\n```python\n$a$\n```\n$b$"
        let (_, p) = protect(source)
        #expect(p.spans.map(\.tex) == ["b"])
    }

    @Test func longerFenceKeepsInnerFences() {
        let source = "````md\n```\n$a$\n```\n````\n$b$"
        let (_, p) = protect(source)
        #expect(p.spans.map(\.tex) == ["b"])
    }

    @Test(arguments: [
        // Fence inside a blockquote.
        "> ```\n> x=$a;y=$c\n> ```\n$b$",
        // A blockquoted fence ends with the blockquote even without a closing fence.
        "> ```\n> x=$a;y=$c\n\n$b$",
        // Inside an unquoted fence, "> ```" is content, not a closing fence.
        "```\n> ```\nx=$a;y=$c\n```\n$b$",
        // Nested blockquotes.
        "> > ~~~\n> > x=$a;y=$c\n> > ~~~\n$b$",
    ])
    func blockquoteFences(_ source: String) {
        let (_, p) = protect(source)
        #expect(p.spans.map(\.tex) == ["b"])
    }

    @Test func backtickRunWithBackticksInInfoIsACodeSpanNotAFence() {
        let (_, p) = protect("```js``` and $a$\n\n$b$")
        #expect(p.spans.map(\.tex) == ["a", "b"])
    }

    @Test func restoreReplacesOnlyWellFormedTokens() {
        let spans = [MathProtector.Span(tex: "x", display: false), MathProtector.Span(tex: "y", display: true)]
        let text = "a \(MathProtector.token(0)) b \(MathProtector.token(1)) c \(MathProtector.token(7)) \u{E000}M\u{E000}"
        let restored = MathProtector.restore(text, spans: spans, using: MathProtector.source)
        #expect(restored == "a $x$ b $$y$$ c \(MathProtector.token(7)) \u{E000}M\u{E000}")
    }

    @Test func multiLineDisplayMathKeepsLineMap() {
        let source = "a\n\n$$\nx\ny\n$$\n\nb"
        let (out, p) = protect(source)
        #expect(p.spans.count == 1)
        #expect(p.spans[0].display)
        #expect(p.spans[0].tex == "\nx\ny\n")
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == p.lineMap.count)
        #expect(lines.last == "b")
        #expect(p.lineMap == [1, 2, 3, 7, 8])
    }

    @Test func inlineMathAcrossOneNewlineKeepsLineMap() {
        let (out, p) = protect("x $a\nb$ y\nz")
        #expect(p.spans.map(\.tex) == ["a\nb"])
        #expect(out.split(separator: "\n").count == 2)
        #expect(p.lineMap == [1, 3])
    }

    @Test func multiLineCodeSpanKeepsLineMap() {
        let (_, p) = protect("`a\nb` $x$\nc")
        #expect(p.spans.map(\.tex) == ["x"])
        #expect(p.lineMap == [1, 2, 3])
    }

    @Test func croatianAndEmojiAroundMath() {
        let (_, p) = protect("Čćž $\\alpha$ 🚀 $\\beta$ đ")
        #expect(p.spans.map(\.tex) == ["\\alpha", "\\beta"])
    }
}
