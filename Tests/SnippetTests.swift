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
    for declaration in ["<!DOCTYPE", "<!ENTITY", "<!DoCtYpE", "<!eNTiTy"] {
        let marker = "<folders><!-- " + declaration + " --></folders>"
        try mustFail("preserve the declaration restriction") { _ = try SnippetXML.decode(Data(marker.utf8)) }
    }
    for byte: UInt8 in [0, 0xff] {
        let invalid = Data("<folders>".utf8) + Data([byte]) + Data("</folders>".utf8)
        try mustFail("require UTF-8 and no NUL") { _ = try SnippetXML.decode(invalid) }
    }
    let plain = Folder(name: "Быстрый импорт", snippets: [Snippet(name: "✓", text: "Номер ① ✨!")])
    let again = try SnippetXML.decode(SnippetXML.encode([plain]))
    try expect(again.first?.equivalent(to: plain) == true, "unescaped UTF-8 round trip")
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

func checkXMLAudit(_ dir: URL) throws {
    let values = ["", "   ", "\t", "\n", "\r\n", "Строка & <🧵>", "e\u{0301}"]
    let sample = Folder(
        name: " ", enabled: false, shortcut: KeyChord(code: 12, flags: KeyChord.cmd),
        snippets: values.map { Snippet(name: $0, text: $0, enabled: false, macros: true) })
    let decoded = try unwrap(SnippetXML.decode(SnippetXML.encode([sample])).first)
    try expect(
        decoded.equivalent(to: sample) && decoded.shortcut == sample.shortcut, "byte-exact whitespace round trip")
    let numeric =
        "<folders><folder enabled=\"0\"><title>x</title><snippets><snippet macros=\"1\"><title>y</title><content>  </content></snippet></snippets></folder></folders>"
    let example = try unwrap(SnippetXML.decode(Data(numeric.utf8)).first)
    try expect(!example.enabled && example.snippets[0].macros && example.snippets[0].text == "  ", "legacy bool flags")
    for bad in [
        numeric.replacingOccurrences(of: "\"0\"", with: "\"maybe\""),
        numeric.replacingOccurrences(of: "</content>", with: "</content><content>x</content>"),
        numeric.replacingOccurrences(of: "</snippets>", with: "<snip/></snippets>"),
    ] {
        try mustFail("reject ambiguous XML") { _ = try SnippetXML.decode(Data(bad.utf8)) }
    }
    let huge = Folder(
        name: "Escape",
        snippets: (1...4).map { Snippet(name: String($0), text: String(repeating: "&", count: mebibyte)) })
    let count = Folder(name: "Rows", snippets: (1...10001).map { Snippet(name: String($0), text: "a") })
    let escaped = try SnippetXML.encodeParts([huge])
    let escapeURL = dir.appendingPathComponent("Escaped.xml")
    try SnippetXML.write(escaped, to: escapeURL)
    try expect(
        try escaped.count == 1 && SnippetXML.read([escapeURL]).first?.equivalent(to: huge) == true,
        "four MiB of ampersands round-trip in one file")
    let bytes = Folder(
        name: "Bytes",
        snippets: (1...16).map { Snippet(name: String($0), text: String(repeating: "x", count: mebibyte)) })
    for f in [bytes, count] {
        let start = Date()
        let parts = try SnippetXML.encodeParts([f])
        try expect(
            parts.count == 2 && parts.allSatisfy { $0.count <= SnippetXML.maxBytes },
            "export splits by bytes or item count")
        let destination = dir.appendingPathComponent(f.name, isDirectory: true)
        try SnippetXML.write(parts, to: destination)
        let urls = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        let result = try SnippetXML.read(Array(urls.reversed()))
        try expect(result.count == 1 && f.equivalent(to: result[0]), "folder fragments reassembled")
        try mustFail("missing batch part") { _ = try SnippetXML.decodeParts([parts[0]]) }
        print("XML round trip \(f.name), \(parts.count) files, \(Int(Date().timeIntervalSince(start)*1000)) ms")
    }
    let merged = FolderMerge(existing: [sample], incoming: [decoded], shortcuts: [:])
    try expect(merged.duplicates == 1 && merged.folders.count == 1, "default XML import is idempotent")
    let both = FolderMerge(existing: [sample], incoming: [decoded], shortcuts: [:], keepDuplicates: true)
    try expect(both.folders.count == 2, "explicit duplicate import")
}
