import Foundation

func checkSnippets() throws {
    let xml = """
        <folders><folder><title>Personal &amp; work</title><snippets>
        <snippet><title>One</title><content>  a &#13;
        b  </content></snippet>
        </snippets></folder></folders>
        """
    let old = try SnippetXML.decode(Data(xml.utf8))
    try expect(old.first?.name == "Personal & work", "old folder")
    try expect(old.first?.snippets.first?.text == "  a \r\nb  ", "keep whitespace")
    try expect(old.first?.snippets.first?.macros == false, "import literal")
    let folder = Folder(
        name: "A <> B", enabled: false, shortcut: KeyChord(code: 12, flags: KeyChord.cmd),
        snippets: [Snippet(name: "Тест", text: "<>&🧵\r\n", enabled: false, macros: true)])
    let imported = try unwrap(SnippetXML.decode(SnippetXML.encode([folder])).first)
    try expect(!imported.enabled && imported.name == folder.name, "folder flags")
    try expect(imported.shortcut == folder.shortcut, "folder chord")
    try expect(imported.snippets.first?.enabled == false && imported.snippets.first?.macros == true, "snippet flags")
    try expect(imported.snippets.first?.text == folder.snippets.first?.text, "snippet text")
    try mustFail("untrusted XML") { _ = try SnippetXML.decode(Data("<!DOCTYPE folders><folders/>".utf8)) }
    try mustFail("wrong root") { _ = try SnippetXML.decode(Data("<items/>".utf8)) }
    try mustFail("malformed XML") { _ = try SnippetXML.decode(Data("<folders><folder>".utf8)) }
    var t = Template()
    t.locale = Locale(identifier: "en_US_POSIX")
    t.zone = try unwrap(TimeZone(secondsFromGMT: 0))
    t.now = Date(timeIntervalSince1970: 0)
    t.clipboard = { "  helloWorld " }
    t.history = { "item\($0)" }
    try expect(try t.render("{{date+1d:yyyy-MM-dd}}").text == "1970-01-02", "date")
    try expect(try t.render("{{date:endOfMonth:yyyy-MM-dd}}").text == "1970-01-31", "end")
    try expect(try t.render("{{history:1..3}}").text == "item1\nitem2\nitem3", "range")
    try expect(try t.render("🍎{{cursor}}x").cursor == 2, "cursor units")
    try expect(try t.render("{{clipboard|trim|snakecase|uppercase}}").text == "HELLO_WORLD", "modifier pipeline")
    try expect(try t.render("{{clipboard|trim|replace:World:}}").text == "hello", "delete through replace")
    try expect(try t.render("{{clipboard|urlencode|urldecode}}").text == "  helloWorld ", "URL pair")
    try expect(try t.render("{{unknown}}").text == "{{unknown}}", "literal")
    t.clipboard = { "{{timestamp}}" }
    try expect(try t.render("{{clipboard}}").text == "{{timestamp}}", "no nested execution")
    try mustFail("range limit") { _ = try t.render("{{history:1..1001}}") }
    try mustFail("duplicate cursor") { _ = try t.render("{{cursor}}x{{cursor}}") }
    t.clipboard = { throw Issue.privacy }
    try mustFail("protected input") { _ = try t.render("{{clipboard}}") }
}
