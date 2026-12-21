import AppKit

let cleanupExamples = [
    (" +7\u{00a0}(000)\u{202f}123-45‑67 ", "+70001234567"),
    (" −1\u{202f}234\u{00a0}567,00 ₽ ", "-1234567,00"),
    (" Докумен\u{ad}та\u{200b}ция ", "Документация"),
    ("«Test» и „слово“ ‘ok’", "\"Test\" и \"слово\" 'ok'"),
    ("aa,\"b\"\nx", "\"aa,\"\"b\"\"\nx\""),
    ("<a> & {{date}}", "&lt;a&gt; &amp; {{date}}"),
]

func checkTextActions() throws {
    let lab = cleanupExamples
    try expect(Cleanup.allCases.count == lab.count, "all six built-in actions")
    for (action, pair) in zip(Cleanup.allCases, lab) {
        try expect(action.apply(pair.0) == pair.1, "quick cleanup \(action)")
    }
    try expect(TextLayout.en.convert("Ghbdtn!", to: .ru) == "Привет!", "English to Russian")
    try expect(TextLayout.en.convert("~; \u{60} #", to: .ru) == "Ёж ё №", "yo and number sign")
    try expect(TextLayout.en.convert("\\|", to: .uk) == "ґҐ", "Ukrainian G")
    for language in TextLayout.allCases where language != .en {
        let keys = "AbcXYZ[;':,./?~|\\#@^&"
        try expect(language.convert(TextLayout.en.convert(keys, to: language), to: .en) == keys, "layout round-trip")
    }
    try expect(TextLayout.uk.convert("Її Єє Іі", to: .en) == "}] \"' Ss", "Ukrainian to English")
    try expect(TextLayout.ru.convert("Ыы", to: .uk) == "Іі", "Russian to Ukrainian")
    let english = TextLayout.en
    try expect(english.convert("vbcnj", to: .uk, keyboard: .mac) == "місто", "Mac І on B")
    try expect(english.convert("vscnj", to: .uk, keyboard: .pc) == "місто", "PC І on S")
    try expect(english.convert("\\|^&*", to: .ru, keyboard: .mac) == "ёЁ,.;", "Mac punctuation and yo")
    try expect(english.convert("\u{60}~\\|", to: .uk, keyboard: .pc) == "ґҐʼ₴", "Ukrainian PC symbols")
    try expect(TextLayout.ru.convert("ЁË", to: .en, keyboard: .pc) == "~~", "both forms of PC uppercase yo")
    try expect(english.options("Ghbdtn!", to: .ru) == [.mac], "no redundant choices on equivalent keyboards")
    try expect(english.options("vscnj", to: .uk) == [.mac, .pc], "only distinct Ukrainian results")
    try expect(SearchSnapshot.layoutAlternatives("vbcnj").contains("місто"), "Mac Ukrainian query")
    try expect(SearchSnapshot.layoutAlternatives("місто").contains("vbcnj"), "Mac Ukrainian reverse query")
    for keyboard in TextLayout.Keyboard.allCases {
        let input = "qwertyuiop[]asdfghjkl;'zxcvbnm,.QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>/?\u{60}~\\|@#$%^&* 💡"
        for language in [TextLayout.ru, TextLayout.uk] {
            let converted = english.convert(input, to: language, keyboard: keyboard)
            try expect(language.convert(converted, to: .en, keyboard: keyboard) == input, "keyboard round-trip")
        }
    }
    try expect(try TextChange.spaces.apply("a   b\n\nc") == "a b\n\nc", "keep paragraphs")
    let mixed = "Одно\nпредложение\n\nx = 3\nwww.site.com\nстрока\n  код"
    try expect(
        try TextChange.wrap.apply(mixed) == mixed.replacingOccurrences(of: "Одно\n", with: "Одно "), "prose only")
    for (change, result) in [
        (TextChange.camelcase, "helloWorld"), (.snakecase, "hello_world"), (.kebabcase, "hello-world"),
    ] {
        try expect(try change.apply("Hello World") == result, "share template filters")
    }
    let link = "https://example.org/a%2Fb?utm_source=a&x=3+4&x=%20&fbclid=1&empty=&gclid=2#часть"
    let output = try unwrap(WebLink(link)?.cleaned())
    try expect(
        output.0 == "https://example.org/a%2Fb?x=3+4&x=%20&empty=#часть" && output.1 == 3, "preserve exact octets")
    for value in [
        "sig=A", "%74oken=secret", "X-Amz-Signature=b", "access_key=c", "k=abc", "opaque", "d=aGVsbG8K==",
        "url=https%3A%2F%2Fexample.org", "code=oneTime", "state=opaque",
    ] {
        try expect(WebLink("https://example.org/?\(value)&utm_medium=ads")?.cleaned() == nil, "skip access links")
    }
    for route in ["login/abc", "one-time/123", "reset-password", "activate/short", "mapping;id=4"] {
        try expect(
            WebLink("https://example.org/\(route)?utm_content=ad")?.cleaned() == nil,
            "do not change access-bearing paths")
    }
    for value in [
        "file:///tmp/test", "https://a@b", "mailto:test@example.org", "javascript:alert(0)", "http:///",
        "https://bad host/", "https://example.org/%0aexample", "https://ex%20ample.org",
    ] {
        try expect(WebLink(value) == nil, "never open unsupported or ambiguous URL")
    }
    let compact = #"{"n":900719925474099312340000.5000e-09,"n":"\uD83C\uDF0D \n \\/","a":[null,false,true,{},[]]}"#
    let formatted = try JSONText.transform(compact, mode: .pretty)
    try expect(
        try formatted.contains("\n  \"n\"") && JSONText.transform(formatted, mode: .compact) == compact,
        "JSON token preservation")
    for invalid in [
        #"{"a":1,}"#, "[1 2]", "1.", "00", "1e+", "true x", #""\uD800""#, #""\U1234""#, "[",
        String(repeating: "[", count: 129),
    ] {
        try mustFail("reject invalid or ambiguous JSON") { _ = try JSONText.transform(invalid, mode: .check) }
    }
    var p = Preferences()
    for c in ["rgb(-2 0 0)", "rgb(256 1 1)", "hsl(32 103% 1%)", "rgba(1,2,3,1.3)", "light", "orange"] {
        try expect(Swatch.parse(c, prefs: p) == nil, "no clamping or guesses")
    }
    for format in ColorStyle.allCases {
        let representation = try format.converted("#10203080", prefs: p)
        try expect(try ColorStyle.hex.converted(representation, prefs: p) == "#10203080", "alpha survives \(format)")
    }
    p.cssNames = true
    try expect(try ColorStyle.hex.converted("red", prefs: p) == "#FF0000", "respect CSS names")
}
