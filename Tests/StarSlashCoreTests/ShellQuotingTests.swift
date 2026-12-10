import Testing
@testable import StarSlashCore

@Test func quotesUnsafeArguments() {
    #expect(ShellQuoting.quote("plain-arg") == "plain-arg")
    #expect(ShellQuoting.quote("with space") == "'with space'")
    #expect(ShellQuoting.quote("it's") == "'it'\\''s'")
    #expect(ShellQuoting.quote("") == "''")
}
