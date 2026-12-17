import Foundation
import JavaScriptCore

/// Renders Markdown to HTML with markdown-it (CommonMark plus GitHub
/// extensions, footnotes, alerts, math and sanitized raw HTML), run in
/// JavaScriptCore from the bundled `markdown-renderer.js`. Its source lives in
/// `Tools/markdown-renderer`.
enum MarkdownHTMLRenderer {
    /// Where the bundled renderer script is read from. Checks outside the app
    /// bundle point this at the file in `Sources/MarkdownViewer/Resources`.
    nonisolated(unsafe) static var rendererScriptURL: URL? =
        Bundle.main.url(forResource: "markdown-renderer", withExtension: "js")

    // MARK: - Full HTML document

    /// A standalone document, used for rich text copies. It cannot load
    /// KaTeX's stylesheet, so math is written as TeX source instead.
    static func buildFullHTML(markdown: String, fontSize: Double, theme: MarkdownTheme) -> String {
        let body = renderMarkdownDocument(markdown, mathAsText: true)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style id="__markdown_theme_variables__">
        \(theme.cssVariableRule)
        </style>
        <style>
        \(stylesheet(fontSize: fontSize))
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    /// The document stylesheet shared by the web view and rich text copies.
    /// Colors come from the theme's CSS variables.
    static func stylesheet(fontSize: Double) -> String {
        """
        body {
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
            font-size: \(fontSize)px;
            line-height: 1.45;
            color: var(--md-fg);
            background: var(--md-bg);
            max-width: 720px;
            margin: 0 auto;
            padding: 24px 40px 40px;
            -webkit-font-smoothing: antialiased;
            overflow-wrap: break-word;
        }
        h1 { font-size: \(fontSize * 2.0)px; font-weight: 700; margin: 1em 0 0.4em; }
        h2 { font-size: \(fontSize * 1.5)px; font-weight: 600; margin: 0.9em 0 0.4em; }
        h3 { font-size: \(fontSize * 1.25)px; font-weight: 600; margin: 0.7em 0 0.3em; }
        h4 { font-size: \(fontSize * 1.1)px; font-weight: 600; margin: 0.6em 0 0.2em; }
        h5 { font-size: \(fontSize)px; font-weight: 600; margin: 0.6em 0 0.2em; }
        h6 { font-size: \(fontSize * 0.9)px; font-weight: 600; margin: 0.6em 0 0.2em; color: var(--md-secondary); }
        h1, h2 { padding-bottom: 0.25em; border-bottom: 1px solid var(--md-border); }
        h1, h2, h3, h4, h5, h6, .footnote-item { scroll-margin-top: 64px; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; }
        body > :first-child { margin-top: 0.5em; }
        p { margin: 0.65em 0; }
        a { color: var(--md-link); text-decoration: none; }
        a:hover { text-decoration: underline; }
        code {
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.85em;
            background: var(--md-inline-code-bg);
            color: var(--md-inline-code-fg);
            padding: 0.05em 0.15em;
            border-radius: 3px;
        }
        pre {
            background: var(--md-code-bg);
            border: 1px solid var(--md-border);
            border-radius: 6px;
            padding: 12px 16px;
            overflow-x: auto;
            margin: 0.8em 0;
            /* Tight enough for box-drawing characters to join up. */
            line-height: 1.3;
        }
        pre code {
            background: none;
            color: inherit;
            padding: 0;
        }
        pre.mermaid {
            box-sizing: border-box;
            padding: 16px;
            overflow-x: auto;
            text-align: center;
        }
        .mermaid svg {
            display: block;
            height: auto;
            max-width: none;
            margin: 0 auto;
        }
        pre.mermaid-error {
            border-color: #c94040;
            color: var(--md-fg);
            white-space: pre-wrap;
        }
        blockquote {
            border-left: 3px solid var(--md-border);
            margin: 0.6em 0;
            padding: 0.2em 0 0.2em 16px;
            color: var(--md-secondary);
        }
        table {
            border-collapse: collapse;
            margin: 0.8em 0;
            width: auto;
            overflow-x: auto;
            display: block;
        }
        /* Tables sit in the text column and only grow past it, centered, when
           their content needs the room, up to the window width. */
        body > table {
            box-sizing: border-box;
            width: max-content;
            min-width: 100%;
            max-width: calc(100vw - 80px);
            position: relative;
            left: 50%;
            transform: translateX(-50%);
        }
        th, td {
            border: 1px solid var(--md-border);
            padding: 6px 13px;
            text-align: left;
        }
        th {
            font-weight: 600;
            background: var(--md-table-header-bg);
        }
        tr:nth-child(even) td {
            background: var(--md-table-stripe-bg);
        }
        blockquote > :first-child { margin-top: 0; }
        blockquote > :last-child { margin-bottom: 0; }
        ul, ol { padding-left: 1.6em; margin: 0.5em 0; }
        li > ul, li > ol { margin: 0; }
        li > p { margin: 0.25em 0; }
        .task-list-item { list-style-type: none; }
        .task-list-item-checkbox {
            -webkit-appearance: none;
            appearance: none;
            box-sizing: border-box;
            width: 0.95em;
            height: 0.95em;
            margin: 0 0.45em 0.15em -1.45em;
            vertical-align: middle;
            border: 1.5px solid var(--md-secondary);
            border-radius: 3px;
            background: transparent center / 80% no-repeat;
            opacity: 1;
        }
        .task-list-item-checkbox:checked {
            border-color: var(--md-link);
            background-color: var(--md-link);
            background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'%3E%3Cpath d='M3 8.5l3 3 7-7' fill='none' stroke='white' stroke-width='2.2' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E");
        }
        li { margin: 0.1em 0; }
        hr { border: none; border-top: 1px solid var(--md-border); margin: 1.2em 0; }
        img, video { max-width: 100%; height: auto; border-radius: 4px; }
        figure { margin: 1em 0; text-align: center; }
        figcaption { margin-top: 0.4em; font-size: 0.875em; color: var(--md-secondary); }
        details { margin: 0.7em 0; }
        summary { cursor: default; font-weight: 600; }
        details[open] > summary { margin-bottom: 0.4em; }
        dl { margin: 0.7em 0; }
        dt { font-weight: 600; margin-top: 0.6em; }
        dd { margin: 0.2em 0 0.4em 1.5em; }
        kbd {
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.8em;
            padding: 0.1em 0.4em;
            border: 1px solid var(--md-border);
            border-bottom-width: 2px;
            border-radius: 4px;
            background: var(--md-code-bg);
        }
        mark { background: rgba(255, 213, 0, 0.35); color: inherit; border-radius: 2px; }
        sup, sub { line-height: 0; }
        .footnote-ref a, .footnote-backref { text-decoration: none; }
        .footnotes-sep { margin-top: 2em; }
        .footnotes { font-size: 0.875em; color: var(--md-secondary); }
        .footnotes ol { padding-left: 1.4em; }
        .markdown-alert {
            --alert-color: #2f81f7;
            margin: 0.65em 0;
            padding: 0.1em 1em;
            border-left: 3px solid var(--alert-color);
        }
        .markdown-alert-tip { --alert-color: #2da44e; }
        .markdown-alert-important { --alert-color: #8957e5; }
        .markdown-alert-warning { --alert-color: #bf8700; }
        .markdown-alert-caution { --alert-color: #e5534b; }
        .markdown-alert > :first-child { margin-top: 0; }
        .markdown-alert > :last-child { margin-bottom: 0; }
        .markdown-alert-title {
            display: flex;
            align-items: center;
            gap: 0.5em;
            margin-bottom: 0.2em;
            font-weight: 600;
            color: var(--alert-color);
        }
        .markdown-alert-title svg { fill: currentColor; flex: none; }
        .markdown-alert-title + * { margin-top: 0; }
        .katex-block { overflow-x: auto; overflow-y: hidden; padding: 0.2em 0; }
        .katex-error { color: #e5534b; }
        .markdown-render-error { white-space: pre-wrap; }
        .frontmatter {
            margin: 0 0 36px;
            padding: 0;
            border: 1px solid var(--md-frontmatter-border);
            border-radius: 8px;
            background:
                linear-gradient(90deg, var(--md-frontmatter-gutter) 0 42px, transparent 42px),
                var(--md-frontmatter-bg);
            color: var(--md-frontmatter-value);
            box-shadow: inset 0 1px 0 var(--md-frontmatter-shadow);
            overflow: hidden;
        }
        .frontmatter-header {
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 14px;
            min-height: 34px;
            padding: 0 13px 0 54px;
            border-bottom: 1px solid var(--md-frontmatter-block-border);
            background: var(--md-frontmatter-header-bg);
        }
        .frontmatter-title {
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.72em;
            font-weight: 650;
            letter-spacing: 0;
            color: var(--md-frontmatter-title);
        }
        .frontmatter-delimiter {
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.76em;
            color: var(--md-frontmatter-delimiter);
        }
        .frontmatter-grid {
            display: grid;
            grid-template-columns: minmax(136px, max-content) minmax(0, 1fr);
            column-gap: 10px;
            row-gap: 0;
            margin: 0;
            padding: 12px 16px 14px 54px;
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.86em;
            line-height: 1.7;
        }
        .frontmatter-code {
            margin: 0;
            padding: 18px 18px 18px 54px;
            border: 0;
            border-radius: 0;
            background: transparent;
            overflow-x: auto;
            white-space: pre-wrap;
        }
        .frontmatter-code code {
            display: block;
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.9em;
            line-height: 1.7;
            background: transparent;
            color: var(--md-frontmatter-code-fg);
            padding: 0;
        }
        .frontmatter-key {
            margin: 0;
            color: var(--md-frontmatter-key);
            overflow-wrap: anywhere;
        }
        .frontmatter-key::after {
            content: ":";
            color: var(--md-frontmatter-punctuation);
        }
        .frontmatter-value {
            margin: 0;
            min-width: 0;
            color: var(--md-frontmatter-value);
        }
        .frontmatter-scalar,
        .frontmatter-string,
        .frontmatter-date,
        .frontmatter-number {
            overflow-wrap: anywhere;
        }
        .frontmatter-string {
            color: var(--md-frontmatter-string);
        }
        .frontmatter-date,
        .frontmatter-number {
            font-variant-numeric: tabular-nums;
            color: var(--md-frontmatter-number);
        }
        .frontmatter-boolean {
            font-variant-numeric: tabular-nums;
            color: var(--md-frontmatter-boolean);
        }
        .frontmatter-null {
            color: var(--md-frontmatter-null);
        }
        .frontmatter-punctuation {
            color: var(--md-frontmatter-punctuation);
        }
        .frontmatter-array {
            overflow-wrap: anywhere;
        }
        .frontmatter-block {
            margin: 3px 0 5px;
            padding: 9px 11px;
            border-radius: 6px;
            border: 1px solid var(--md-frontmatter-block-border);
            background: var(--md-frontmatter-block-bg);
            white-space: pre-wrap;
        }
        .frontmatter-block code {
            font-size: 1em;
            line-height: 1.55;
        }
        .frontmatter-footer {
            padding: 0 16px 13px 54px;
            font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            font-size: 0.86em;
            line-height: 1;
            color: var(--md-frontmatter-delimiter);
        }
        .sy-comment { color: var(--md-syntax-comment); font-style: italic; }
        .sy-key { color: var(--md-syntax-key); }
        .sy-string { color: var(--md-syntax-string); }
        .sy-number { color: var(--md-syntax-number); }
        .sy-keyword { color: var(--md-syntax-keyword); }
        .sy-boolean { color: var(--md-syntax-boolean); }
        .sy-punctuation { color: var(--md-syntax-punctuation); }
        mark.markdown-find-hit {
            background: rgba(255, 213, 0, 0.55);
            color: inherit;
            border-radius: 2px;
            padding: 0 1px;
            box-shadow: 0 0 0 1px rgba(255, 213, 0, 0.55);
        }
        mark.markdown-find-current {
            background: rgba(255, 138, 0, 0.95);
            color: #1a1a1a;
            box-shadow: 0 0 0 1px rgba(255, 138, 0, 0.95), 0 0 0 3px rgba(255, 138, 0, 0.25);
        }
        """
    }

    static func containsMermaidDiagram(_ html: String) -> Bool {
        html.contains("<pre class=\"mermaid\">")
    }

    static func containsMath(_ html: String) -> Bool {
        html.contains("<span class=\"katex\">")
    }

    // MARK: - Document sections

    /// - Parameter mathAsText: Write math as TeX in `<code>` rather than KaTeX
    ///   markup, for consumers without KaTeX's stylesheet.
    static func renderMarkdownDocument(_ text: String, mathAsText: Bool = false) -> String {
        guard let frontMatter = splitFrontMatter(from: text) else {
            return markdownToHTML(text, mathAsText: mathAsText)
        }

        let frontMatterHTML = renderFrontMatter(frontMatter.yaml)
        let markdownHTML = markdownToHTML(frontMatter.body, mathAsText: mathAsText)
        if markdownHTML.isEmpty {
            return frontMatterHTML
        }
        return [frontMatterHTML, markdownHTML].joined(separator: "\n")
    }

    private static func splitFrontMatter(from text: String) -> (yaml: String, body: String)? {
        let textWithoutBOM = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        let lines = textWithoutBOM.components(separatedBy: "\n")

        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            return nil
        }

        for index in lines.indices.dropFirst() {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "---" || trimmed == "..." {
                let yaml = lines[1..<index].joined(separator: "\n")
                let body = index + 1 < lines.count ? lines[(index + 1)...].joined(separator: "\n") : ""
                return (yaml, body)
            }
        }

        return nil
    }

    // MARK: - Frontmatter rendering

    private static func renderFrontMatter(_ yaml: String) -> String {
        return """
        <section class="frontmatter" aria-label="Frontmatter">
        <div class="frontmatter-header">
        <span class="frontmatter-title">frontmatter</span>
        <span class="frontmatter-delimiter">---</span>
        </div>
        <pre class="frontmatter-code"><code>\(highlightCode(yaml, language: "yaml"))</code></pre>
        <div class="frontmatter-footer">---</div>
        </section>
        """
    }

    // MARK: - Markdown → HTML

    private static func markdownToHTML(_ text: String, mathAsText: Bool) -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        if let html = MarkdownEngine.shared.render(text, mathAsText: mathAsText) {
            return html
        }
        // The renderer script ships with the app, so this only happens in a
        // broken build. Show the source rather than an empty page.
        return "<pre class=\"markdown-render-error\">\(escapeHTML(text))</pre>"
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - Syntax highlighting

    fileprivate static func highlightCode(_ code: String, language: String) -> String {
        let escaped = escapeHTML(code)
        switch language {
        case "yaml", "yml": return highlightYAML(escaped)
        case "json": return highlightJSON(escaped)
        case "swift": return highlightSwift(escaped)
        case "javascript", "js", "typescript", "ts": return highlightJS(escaped)
        case "python", "py": return highlightPython(escaped)
        case "shell", "bash", "sh", "zsh": return highlightShell(escaped)
        default: return escaped
        }
    }

    private static func highlightYAML(_ code: String) -> String {
        var result: [String] = []
        for line in code.components(separatedBy: "\n") {
            var contentPart = line
            var commentPart = ""

            if let range = line.range(of: #"(#.*)$"#, options: .regularExpression) {
                commentPart = "<span class=\"sy-comment\">\(line[range])</span>"
                contentPart = String(line[..<range.lowerBound])
            }

            var highlighted = contentPart
            if let range = highlighted.range(of: #"^(\s*)([\w\-./&quot;@][^:]*?)(:)"#, options: .regularExpression) {
                let match = String(highlighted[range])
                let replaced = match.replacingOccurrences(
                    of: #"^(\s*)([\w\-./&quot;@][^:]*?)(:)"#,
                    with: "$1<span class=\"sy-key\">$2</span><span class=\"sy-punctuation\">$3</span>",
                    options: .regularExpression
                )
                highlighted = replaced + String(highlighted[range.upperBound...])
            }
            highlighted = highlighted.replacingOccurrences(
                of: #"(&#39;[^&#]*?&#39;|&quot;[^&]*?&quot;)"#,
                with: "<span class=\"sy-string\">$1</span>", options: .regularExpression)
            highlighted = highlighted.replacingOccurrences(
                of: #"\b(true|false|yes|no|null|~)\b"#,
                with: "<span class=\"sy-boolean\">$1</span>", options: .regularExpression)
            highlighted = highlighted.replacingOccurrences(
                of: #"(?<=:\s)(\d+\.?\d*)\b"#,
                with: "<span class=\"sy-number\">$1</span>", options: .regularExpression)
            result.append(highlighted + commentPart)
        }
        return result.joined(separator: "\n")
    }

    private static func highlightJSON(_ code: String) -> String {
        var result = code
        result = result.replacingOccurrences(
            of: #"(&quot;[^&]*?&quot;)(\s*:)"#,
            with: "<span class=\"sy-key\">$1</span><span class=\"sy-punctuation\">$2</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"(:\s*)(&quot;[^&]*?&quot;)"#,
            with: "$1<span class=\"sy-string\">$2</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"\b(\d+\.?\d*)\b"#,
            with: "<span class=\"sy-number\">$1</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"\b(true|false|null)\b"#,
            with: "<span class=\"sy-boolean\">$1</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"([\{\}\[\]])"#,
            with: "<span class=\"sy-punctuation\">$1</span>", options: .regularExpression)
        return result
    }

    private static func highlightSwift(_ code: String) -> String {
        let keywords = [
            "import", "func", "var", "let", "struct", "class", "enum", "protocol",
            "if", "else", "guard", "switch", "case", "default", "for", "while", "repeat",
            "return", "throw", "throws", "try", "catch", "do", "break", "continue",
            "public", "private", "internal", "fileprivate", "open", "static", "override",
            "init", "deinit", "self", "Self", "super", "nil", "true", "false",
            "async", "await", "actor", "some", "any", "where", "in", "as", "is",
            "@State", "@Binding", "@Published", "@Observable", "@Environment",
            "@AppStorage", "@main", "@escaping", "@objc", "@MainActor",
        ]
        return highlightGeneric(code, keywords: keywords, lineComment: "//")
    }

    private static func highlightJS(_ code: String) -> String {
        let keywords = [
            "import", "export", "from", "default", "function", "const", "let", "var",
            "if", "else", "switch", "case", "for", "while", "do", "return", "throw",
            "try", "catch", "finally", "new", "delete", "typeof", "instanceof",
            "class", "extends", "constructor", "this", "super", "async", "await",
            "true", "false", "null", "undefined", "of", "in", "type", "interface",
            "enum", "implements", "readonly", "abstract", "as",
        ]
        return highlightGeneric(code, keywords: keywords, lineComment: "//")
    }

    private static func highlightPython(_ code: String) -> String {
        let keywords = [
            "import", "from", "def", "class", "if", "elif", "else", "for", "while",
            "return", "yield", "try", "except", "finally", "raise", "with", "as",
            "pass", "break", "continue", "and", "or", "not", "in", "is", "lambda",
            "True", "False", "None", "self", "async", "await", "global", "nonlocal",
        ]
        return highlightGeneric(code, keywords: keywords, lineComment: "#")
    }

    private static func highlightShell(_ code: String) -> String {
        let keywords = [
            "if", "then", "else", "elif", "fi", "for", "while", "do", "done",
            "case", "esac", "function", "return", "exit", "export", "local",
            "echo", "cd", "ls", "rm", "cp", "mv", "mkdir", "grep", "sed", "awk",
            "cat", "curl", "wget", "git", "npm", "npx", "yarn", "pnpm",
            "true", "false",
        ]
        return highlightGeneric(code, keywords: keywords, lineComment: "#")
    }

    private static func highlightGeneric(_ code: String, keywords: [String], lineComment: String) -> String {
        var result = code
        result = result.replacingOccurrences(
            of: "(\(NSRegularExpression.escapedPattern(for: lineComment)).*)",
            with: "<span class=\"sy-comment\">$1</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"(&quot;[^&]*?&quot;)"#,
            with: "<span class=\"sy-string\">$1</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"(&#39;[^&#]*?&#39;)"#,
            with: "<span class=\"sy-string\">$1</span>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"\b(\d+\.?\d*)\b"#,
            with: "<span class=\"sy-number\">$1</span>", options: .regularExpression)
        for kw in keywords {
            if kw.hasPrefix("@") {
                result = result.replacingOccurrences(
                    of: "(\(NSRegularExpression.escapedPattern(for: kw)))\\b",
                    with: "<span class=\"sy-keyword\">$1</span>", options: .regularExpression)
            } else if kw == "class" {
                result = result.replacingOccurrences(
                    of: "\\b(\(NSRegularExpression.escapedPattern(for: kw)))\\b(?!\\s*=)",
                    with: "<span class=\"sy-keyword\">$1</span>", options: .regularExpression)
            } else {
                result = result.replacingOccurrences(
                    of: "\\b(\(NSRegularExpression.escapedPattern(for: kw)))\\b",
                    with: "<span class=\"sy-keyword\">$1</span>", options: .regularExpression)
            }
        }
        return result
    }
}

/// One JavaScriptCore context holding markdown-it, created on first use.
/// Calls are serialized because a context must not run on two threads at once.
private final class MarkdownEngine: @unchecked Sendable {
    static let shared = MarkdownEngine()

    private let lock = NSLock()
    private var context: JSContext?
    private var renderFunction: JSValue?
    private var didLoad = false

    func render(_ markdown: String, mathAsText: Bool) -> String? {
        lock.lock()
        defer { lock.unlock() }

        if !didLoad {
            didLoad = true
            load()
        }
        guard let context, let renderFunction else { return nil }

        context.exception = nil
        let result = renderFunction.call(withArguments: [markdown, ["mathAsText": mathAsText]])
        guard context.exception == nil, let result, result.isString else {
            return nil
        }
        return result.toString()
    }

    private func load() {
        guard let url = MarkdownHTMLRenderer.rendererScriptURL,
              let script = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else {
            return
        }

        context.name = "Markdown renderer"
        context.evaluateScript("globalThis.console = { log() {}, info() {}, warn() {}, error() {}, debug() {} };")
        let highlight: @convention(block) (String, String) -> String = { code, language in
            MarkdownHTMLRenderer.highlightCode(code, language: language)
        }
        context.setObject(highlight, forKeyedSubscript: "__markdownHighlight" as NSString)
        context.evaluateScript(script, withSourceURL: url)

        guard context.exception == nil,
              let renderer = context.objectForKeyedSubscript("MarkdownRenderer"),
              let render = renderer.objectForKeyedSubscript("render"),
              render.isObject else {
            return
        }
        self.context = context
        self.renderFunction = render
    }
}
