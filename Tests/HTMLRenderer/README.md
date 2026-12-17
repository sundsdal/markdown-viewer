Run `Tests/HTMLRenderer/run.sh` on macOS with Xcode installed.

Compiles the actual renderer, loads the committed markdown-it bundle (`Sources/MarkdownViewer/Resources/markdown-renderer.js`) into JavaScriptCore, and checks:

- CommonMark structure: soft-wrapped paragraphs, list items and their continuation lines, nesting, blockquotes, hard breaks, setext headings, multiline code spans, and code spans winning over emphasis.
- Link policy: protocol-relative links and images resolve over HTTPS (including the internal `document` hostname collision), query escaping, local paths, anchors, mail links, and blocked schemes, also when hidden with character references or tabs.
- Extensions: tables, task lists, footnotes, GitHub alerts (with an escaped title), heading ids, definition lists, KaTeX math, autolinks, front matter, Mermaid fences and Swift syntax highlighting called from JavaScript.
- Raw HTML: figures, details and relative images survive; scripts, event handlers, styles, iframes, SVG, forms, unsafe URLs and ids reserved for the viewer are removed.
- Speed: a long document renders in under two seconds. JavaScriptCore has no JIT in the app, so slow plugins show up here.

No network access or package downloads are required.
