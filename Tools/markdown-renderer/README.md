# Markdown renderer bundle

The HTML renderer runs [markdown-it](https://github.com/markdown-it/markdown-it) in JavaScriptCore (`MarkdownHTMLRenderer.swift`). This folder holds its source, `src/index.js`, and builds:

- `Sources/MarkdownViewer/Resources/markdown-renderer.js`: markdown-it with footnotes, GitHub alerts, heading ids, definition lists, `==mark==`, emoji shortcodes, task lists and KaTeX math (`$…$`, `$$…$$`, ```` ```math ````), plus an allowlist sanitizer (js-xss) for raw HTML.
- `Sources/MarkdownViewer/Resources/KaTeX/`: KaTeX's stylesheet and WOFF2 fonts, served to the web view only when a document has math.

Both outputs are committed, so building the app needs no Node packages. After changing `src/index.js` or the dependencies:

```sh
cd Tools/markdown-renderer
bun install
bun run build
../../Tests/HTMLRenderer/run.sh
```

JavaScriptCore has no JIT inside the app, so avoid plugins that match text with huge regexes (markdown-it-emoji's matcher took seconds per document; `src/index.js` looks names up instead). `Tests/HTMLRenderer` fails if a long document takes more than two seconds.
