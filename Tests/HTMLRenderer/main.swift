import Foundation

MarkdownHTMLRenderer.rendererScriptURL = URL(fileURLWithPath: CommandLine.arguments[1])

func render(_ source: String) -> String {
    MarkdownHTMLRenderer.renderMarkdownDocument(source)
}

/// markdown-it separates blocks with newlines and keeps soft breaks as
/// newlines, which HTML renders as spaces. Compare without that layout.
func flat(_ html: String) -> String {
    html.replacingOccurrences(of: ">\n", with: ">")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespaces)
}

func expect(_ source: String, _ expected: String, line: UInt = #line) {
    let html = render(source)
    precondition(flat(html) == flat(expected), "Line \(line): expected \(expected)\ngot \(html)")
}

func check(_ condition: Bool, _ message: String, _ html: String, line: UInt = #line) {
    precondition(condition, "Line \(line): \(message)\n\(html)")
}

for (destination, expected) in [
    ("//example.com/path", "https://example.com/path"),
    ("//example.com:8443/a%20b?q=1&lang=en#top", "https://example.com:8443/a%20b?q=1&amp;lang=en#top"),
    ("//document/path", "https://document/path"),
    ("https://example.com/path", "https://example.com/path"),
    ("http://example.com/path", "http://example.com/path"),
    ("images/photo.png", "images/photo.png"),
    ("../images/photo.png", "../images/photo.png"),
    ("/images/photo.png", "/images/photo.png"),
    ("#section", "#section")
] {
    precondition(render("[docs](\(destination))").contains("href=\"\(expected)\""), "Incorrect link: \(destination)")
    precondition(render("![image](\(destination))").contains("src=\"\(expected)\""), "Incorrect image: \(destination)")
}
for destination in ["javascript:document.title=42", "data:text/html,bad", "java\tscript:bad", "javascript&#58;bad"] {
    precondition(!render("[docs](\(destination))").contains("href="), "Unsafe link: \(destination)")
    precondition(!render("![image](\(destination))").contains("src="), "Unsafe image: \(destination)")
}
precondition(render("[mail](mailto:person@example.com)").contains("href=\"mailto:person@example.com\""))
expect("first\nsecond", "<p>first second</p>")
expect("first  \nsecond", "<p>first<br>second</p>")
expect("first\\\nsecond", "<p>first<br>second</p>")
expect("- first\n  **second**", "<ul>\n<li>first <strong>second</strong></li>\n</ul>")
expect("1. first\n   **second**", "<ol>\n<li>first <strong>second</strong></li>\n</ol>")
expect("- first\nsecond", "<ul>\n<li>first second</li>\n</ul>")
precondition(flat(render("> first\n> **second**")).contains("first <strong>second</strong>"))
expect("> first\n>\n> second", "<blockquote>\n<p>first</p>\n<p>second</p>\n</blockquote>")
expect("first **bold\nsecond**", "<p>first <strong>bold second</strong></p>")
expect("first\n\nsecond", "<p>first</p>\n<p>second</p>")
expect("first\n# second", "<p>first</p>\n<h1 id=\"second\">second</h1>")
expect("first\n- second", "<p>first</p>\n<ul>\n<li>second</li>\n</ul>")
// A paragraph followed by `---` is a setext heading, as on GitHub.
expect("first\n---", "<h2 id=\"first\">first</h2>")
expect("first\n\n---", "<p>first</p>\n<hr>")
precondition(render("first\n```\nsecond\n```").hasPrefix("<p>first</p>\n<pre"))
precondition(render("first\n| a |\n|---|\n| b |").contains("</p>\n<table"))
expect("first\r\nsecond", "<p>first second</p>")
expect("first\\\\\nsecond", "<p>first\\ second</p>")
expect("first\\", "<p>first\\</p>")
expect("\u{E000}", "<p>\u{E000}</p>")
expect("`first  \nsecond`", "<p><code>first   second</code></p>")
expect("`first\\\nsecond`", "<p><code>first\\ second</code></p>")
expect("🙂 `first  \nsecond`", "<p>🙂 <code>first   second</code></p>")
expect("`first`  \nsecond", "<p><code>first</code><br>second</p>")
expect("`first  \nsecond", "<p>`first<br>second</p>")
expect("![first  \nsecond](img.png)", "<p><img src=\"img.png\" alt=\"first second\"></p>")
expect("![first\\\nsecond](img.png)", "<p><img src=\"img.png\" alt=\"first second\"></p>")
expect("[first  \nsecond](img.png)", "<p><a href=\"img.png\">first<br>second</a></p>")
// Link destinations cannot contain spaces or line breaks (CommonMark).
expect("![image](images  \nphoto.png)", "<p>![image](images<br>\nphoto.png)</p>")
expect("[docs](docs  \npath)", "<p>[docs](docs<br>\npath)</p>")
check(!render("[docs](javascript:  \nbad)").contains("href"), "Unsafe link across lines", render("[docs](javascript:  \nbad)"))
expect("![\u{E000}](img.png)", "<p><img src=\"img.png\" alt=\"\u{E000}\"></p>")
// CommonMark structure: soft-wrapped lines stay one paragraph, list items keep
// their continuation lines, and code spans win over emphasis.
let wrapped = render("First line\nsecond line.\n\nNext paragraph.")
check(wrapped == "<p>First line\nsecond line.</p>\n<p>Next paragraph.</p>\n", "Soft breaks must not split paragraphs", wrapped)
let list = render("- **Item:** text\n  continued\n  - nested\n- [x] done\n- [ ] open")
check(list.contains("<li><strong>Item:</strong> text\ncontinued\n<ul>\n<li>nested</li>"), "List continuation and nesting", list)
check(list.contains("<ul class=\"contains-task-list\">"), "Task list class", list)
check(list.contains("<li class=\"task-list-item\"><input type=\"checkbox\" class=\"task-list-item-checkbox\" disabled checked> done</li>"), "Checked task", list)
check(list.contains("disabled> open</li>"), "Open task", list)
check(render("`**not bold**`") == "<p><code>**not bold**</code></p>\n", "Emphasis inside code", render("`**not bold**`"))
let table = render("| a | b |\n|:--|--:|\n| `x` | y |")
check(table.contains("<th style=\"text-align:left\">a</th>") && table.contains("<td style=\"text-align:left\"><code>x</code></td>"), "Tables", table)

// Extensions: footnotes, alerts, heading ids, definition lists, math, autolinks.
let footnote = render("Text[^1].\n\n[^1]: Note.")
check(footnote.contains("<a href=\"#fn1\" id=\"fnref1\">") && footnote.contains("<li id=\"fn1\" class=\"footnote-item\">"), "Footnotes", footnote)
let alert = render("> [!WARNING] <img src=x onerror=alert(1)>\n> Careful")
check(alert.contains("<div class=\"markdown-alert markdown-alert-warning\">") && alert.contains("&lt;img src=x onerror=alert(1)&gt;</p><p>Careful</p>"), "Alerts escape their title", alert)
let headings = render("## Mål og avgrensning\n## Mål og avgrensning")
check(headings.contains("<h2 id=\"mål-og-avgrensning\">") && headings.contains("<h2 id=\"mål-og-avgrensning-1\">"), "GitHub heading ids", headings)
check(render("Term\n: Definition").contains("<dl>\n<dt>Term</dt>\n<dd>Definition</dd>\n</dl>"), "Definition lists", render("Term\n: Definition"))
let math = render("Energy $E=mc^2$ costs $5 and $10.\n\n```math\na^2\n```")
check(MarkdownHTMLRenderer.containsMath(math) && math.contains("costs $5 and $10.") && math.contains("katex-display"), "Math", math)
// Rich text copies have no KaTeX stylesheet, so they get the TeX source.
let copiedMath = MarkdownHTMLRenderer.buildFullHTML(markdown: "Energy $E=mc^2$.\n\n$$\na^2\n$$\n\n```math\nb^2\n```", fontSize: 16, theme: .light)
check(!copiedMath.contains("class=\"katex") && copiedMath.contains("<code class=\"math\">E=mc^2</code>"), "Inline math as text", copiedMath)
check(copiedMath.contains("<pre class=\"math\"><code>a^2</code></pre>") && copiedMath.contains("<pre class=\"math\"><code>b^2</code></pre>"), "Block math as text", copiedMath)
check(MarkdownHTMLRenderer.containsMath(render("$x$")), "The web view still gets KaTeX", render("$x$"))
check(render("See https://example.com.").contains("<a href=\"https://example.com\">https://example.com</a>."), "Autolinks", render("See https://example.com."))
check(render("---\ntitle: x\n---\n# Body").contains("<section class=\"frontmatter\"") , "Front matter", render("---\ntitle: x\n---\n# Body"))

// Raw HTML is kept for figures, details and sized images, but only through an
// allowlist: no scripts, handlers, styles or unsafe URLs.
let figure = render("<figure>\n<img src=\"img/a.png\" width=\"300\" onerror=\"x()\" style=\"position:fixed\">\n<figcaption>Caption</figcaption>\n</figure>")
check(figure == "<figure>\n<img src=\"img/a.png\" width=\"300\">\n<figcaption>Caption</figcaption>\n</figure>", "Figures", figure)
let details = render("<details><summary>More</summary>\n\n**inside**\n\n</details>")
check(details.contains("<details><summary>More</summary>") && details.contains("<p><strong>inside</strong></p>"), "Details", details)
for source in [
    "<script>alert(1)</script>",
    "<script>\nalert(1)\n</script>",
    "<img src=x onerror=alert(1)>",
    "<a href=\"javascript:alert(1)\">x</a>",
    "<a href=\"&#106;avascript:alert(1)\">x</a>",
    "<a href=\"java&#x09;script:alert(1)\">x</a>",
    "<iframe src=\"https://example.com\"></iframe>",
    "<svg onload=alert(1)></svg>",
    "<style>body{display:none}</style>",
    "<img srcset=\"a.png 1x, javascript:alert(1) 2x\">",
    "<form action=\"https://example.com\"><input name=a></form>",
    "<div id=\"__markdown_theme_variables__\">x</div>",
    "x <span onclick=\"alert(1)\">y</span>",
] {
    let html = render(source).lowercased()
    for unsafe in ["<script", "alert(1)<", "onerror", "onload", "onclick", "javascript", "<iframe", "<svg", "<style", "<form", "<input", "__markdown"] {
        check(!html.contains(unsafe), "Unsafe HTML survived: \(unsafe)", html)
    }
}
check(render("<a href=\"//example.com/x\">x</a>").contains("href=\"https://example.com/x\""), "Raw HTML protocol-relative links", render("<a href=\"//example.com/x\">x</a>"))
check(render("<img src=\"../a b.png\" alt=\"A\">").contains("<img src=\"../a b.png\" alt=\"A\">"), "Raw HTML relative images", render("<img src=\"../a b.png\" alt=\"A\">"))

// The renderer is loaded once; rendering a long document stays fast.
let longDocument = String(repeating: "## Section\n\nSome *text* with `code`, a [link](https://example.com) and $x^2$.\n\n- one\n- two\n\n```swift\nlet a = 1\n```\n\n", count: 400)
let started = Date()
_ = render(longDocument)
let elapsed = Date().timeIntervalSince(started)
check(elapsed < 2, "Rendering 400 sections took \(elapsed)s", "")

// Mermaid fences keep their escaped source for the web view to draw or restore.
let mermaid = render("```mermaid\ngraph TD\n  A-->B<script>\n```")
check(mermaid == "<pre class=\"mermaid\" data-mermaid-source=\"graph TD\n  A--&gt;B&lt;script&gt;\"><code>graph TD\n  A--&gt;B&lt;script&gt;</code></pre>\n", "Mermaid fence", mermaid)
check(render("```\nflowchart LR\n  A --> B\n```").hasPrefix("<pre class=\"mermaid\""), "Unlabeled flowchart", render("```\nflowchart LR\n  A --> B\n```"))
check(!render("```\nconst graph = 1\n```").contains("mermaid"), "Ordinary unlabeled code", render("```\nconst graph = 1\n```"))
check(render("```swift\nlet a = 1\n```").contains("<span class=\"sy-keyword\">let</span>"), "Swift highlighting through JavaScriptCore", render("```swift\nlet a = 1\n```"))

print("PASS: HTML renderer assertions (CommonMark structure, extensions, raw HTML sanitizing, link policy, Mermaid, performance)")
