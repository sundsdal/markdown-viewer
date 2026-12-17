import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit
import Darwin

struct MarkdownWebView: NSViewRepresentable {
    private static let resourceScheme = "markdown-resource"
    /// Host for the few bundled files a page may load: KaTeX's stylesheet
    /// and fonts. Documents are served from the `document` host.
    private static let bundledResourceHost = "app"
    private static let katexStylesheetName = "katex.min.css"
    let markdown: String
    let sourceFileURL: URL?
    let fontSize: Double
    let theme: MarkdownTheme
    let scrollPosition: RendererScrollPosition
    let scrollApplyToken: UUID
    let source: String
    let synchronizesScroll: Bool
    let searchQuery: String
    let searchIsCaseSensitive: Bool
    let selectedSearchHitIndex: Int
    let onSearchHitCountChange: (Int) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        config.userContentController.add(context.coordinator, name: "scrollPosition")
        config.userContentController.add(context.coordinator, name: "searchHitCount")
        config.setURLSchemeHandler(context.coordinator, forURLScheme: Self.resourceScheme)
        config.userContentController.add(context.coordinator, name: "mermaidRendered")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        loadHTML(in: webView, context: context)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.scrollPosition = scrollPosition
        context.coordinator.source = source
        context.coordinator.synchronizesScroll = synchronizesScroll
        context.coordinator.onSearchHitCountChange = onSearchHitCountChange
        let signature = documentSignature(markdown: markdown, fontSize: fontSize)

        if context.coordinator.loadedDocumentSignature != signature {
            context.coordinator.loadedDocumentSignature = signature
            context.coordinator.lastTheme = theme
            context.coordinator.invalidateSearchHighlightCache()
            loadHTML(in: webView, context: context)
        } else {
            context.coordinator.applyThemeIfNeeded(theme)
            context.coordinator.applySearchIfNeeded(
                query: searchQuery,
                isCaseSensitive: searchIsCaseSensitive,
                selectedIndex: selectedSearchHitIndex
            )
        }

        if context.coordinator.lastApplyToken != scrollApplyToken {
            context.coordinator.lastApplyToken = scrollApplyToken
            context.coordinator.applyScrollPositionIfNeeded()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            scrollPosition: scrollPosition,
            source: source,
            synchronizesScroll: synchronizesScroll,
            searchQuery: searchQuery,
            searchIsCaseSensitive: searchIsCaseSensitive,
            selectedSearchHitIndex: selectedSearchHitIndex,
            onSearchHitCountChange: onSearchHitCountChange,
            documentURL: sourceFileURL
        )
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKURLSchemeHandler {
        weak var webView: WKWebView?
        var scrollPosition: RendererScrollPosition
        var source: String
        var synchronizesScroll: Bool
        var onSearchHitCountChange: (Int) -> Void
        var loadedDocumentSignature: String?
        var lastApplyToken: UUID?
        var lastTheme: MarkdownTheme?
        private var isApplyingScroll = false
        private var pendingSearchQuery: String
        private var pendingSearchIsCaseSensitive: Bool
        private var pendingSelectedSearchHitIndex: Int
        private var appliedSearchQuery: String?
        private var appliedSearchIsCaseSensitive: Bool?
        private var appliedSelectedSearchHitIndex: Int?
        private var hasFinishedInitialLoad = false
        private var lastReportedHitCount = -1
        private let documentURL: URL?
        private var activeSchemeTasks = [ObjectIdentifier: ActiveSchemeTask]()

        private struct ActiveSchemeTask {
            let task: any WKURLSchemeTask
            let cancellationToken: ResourceCancellationToken
        }

        // Resource reads run on a background queue, so everything they touch must
        // be nonisolated. Otherwise Swift 6 inserts MainActor executor checks
        // that trap off the main thread.
        private nonisolated static let maximumResourceSize = 32 * 1024 * 1024
        private nonisolated static let resourceReadChunkSize = 64 * 1024

        private nonisolated final class ResourceCancellationToken: @unchecked Sendable {
            private let lock = NSLock()
            private var isCancelled = false

            func cancel() {
                lock.lock()
                isCancelled = true
                lock.unlock()
            }

            var cancelled: Bool {
                lock.lock()
                defer { lock.unlock() }
                return isCancelled
            }
        }

        private nonisolated enum ResourceReadError: Error {
            case notRegularFile
            case tooLarge
            case cancelled
        }

        init(
            scrollPosition: RendererScrollPosition,
            source: String,
            synchronizesScroll: Bool,
            searchQuery: String,
            searchIsCaseSensitive: Bool,
            selectedSearchHitIndex: Int,
            onSearchHitCountChange: @escaping (Int) -> Void,
            documentURL: URL?
        ) {
            self.scrollPosition = scrollPosition
            self.source = source
            self.synchronizesScroll = synchronizesScroll
            self.pendingSearchQuery = searchQuery
            self.pendingSearchIsCaseSensitive = searchIsCaseSensitive
            self.pendingSelectedSearchHitIndex = selectedSearchHitIndex
            self.onSearchHitCountChange = onSearchHitCountChange
            self.documentURL = documentURL?.resolvingSymlinksInPath()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasFinishedInitialLoad = true
            appliedSearchQuery = nil
            appliedSearchIsCaseSensitive = nil
            appliedSelectedSearchHitIndex = nil
            applyScrollPositionIfNeeded()
            applySearchIfNeeded(
                query: pendingSearchQuery,
                isCaseSensitive: pendingSearchIsCaseSensitive,
                selectedIndex: pendingSelectedSearchHitIndex
            )
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }

            if url.scheme == MarkdownWebView.resourceScheme,
               resourceURL(for: url) == documentURL,
               (navigationAction.navigationType != .linkActivated || url.fragment != nil) {
                decisionHandler(.allow)
                return
            }

            guard navigationAction.navigationType == .linkActivated else {
                // `loadHTMLString` starts from about:blank. All other automatic
                // navigations, including script redirects, must remain blocked.
                decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
                return
            }

            if url.scheme == "about", url.absoluteString.hasPrefix("about:blank#") {
                decisionHandler(.allow)
                return
            }

            if url.scheme == MarkdownWebView.resourceScheme,
               let fileURL = resourceURL(for: url),
               MarkdownWebView.isMarkdownDocument(fileURL) {
                NSWorkspace.shared.open(fileURL)
            } else if let scheme = url.scheme?.lowercased(),
                      ["http", "https", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(url)
            } else if url.isFileURL,
                      MarkdownWebView.isMarkdownDocument(url) {
                NSWorkspace.shared.open(url)
            }

            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
            let taskID = ObjectIdentifier(urlSchemeTask as AnyObject)
            let cancellationToken = ResourceCancellationToken()
            activeSchemeTasks[taskID] = ActiveSchemeTask(task: urlSchemeTask, cancellationToken: cancellationToken)

            // Resolve the file on the main actor; only Sendable values cross to
            // the background read.
            guard let url = urlSchemeTask.request.url,
                  let fileURL = resourceURL(for: url) ?? Self.bundledResourceURL(for: url) else {
                finish(id: taskID, cancellationToken: cancellationToken, error: URLError(.fileDoesNotExist))
                return
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try Self.readResource(at: fileURL, cancellationToken: cancellationToken) }
                let mimeType = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType
                    ?? "application/octet-stream"
                DispatchQueue.main.async { [weak self] in
                    switch result {
                    case .success(let data):
                        self?.finish(id: taskID, cancellationToken: cancellationToken, data: data, mimeType: mimeType)
                    case .failure(let error):
                        self?.finish(id: taskID, cancellationToken: cancellationToken, error: error)
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
            let taskID = ObjectIdentifier(urlSchemeTask as AnyObject)
            activeSchemeTasks.removeValue(forKey: taskID)?.cancellationToken.cancel()
        }

        private func resourceURL(for url: URL) -> URL? {
            guard url.scheme == MarkdownWebView.resourceScheme,
                  url.host == "document",
                  url.path.hasPrefix("/") else {
                return nil
            }
            return URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
        }

        /// Only KaTeX's stylesheet and fonts are reachable; nothing else in the
        /// bundle is exposed to documents.
        private static func bundledResourceURL(for url: URL) -> URL? {
            guard url.scheme == MarkdownWebView.resourceScheme,
                  url.host == MarkdownWebView.bundledResourceHost,
                  url.path.hasPrefix("/") else {
                return nil
            }
            let name = String(url.path.dropFirst())
            guard name == MarkdownWebView.katexStylesheetName
                    || name.range(of: #"^KaTeX_[A-Za-z0-9-]+\.woff2$"#, options: .regularExpression) != nil else {
                return nil
            }
            return Bundle.main.url(forResource: name, withExtension: nil)
        }

        /// Removes and returns the task only if it is still the live request for
        /// this token; stopped or superseded requests must not get callbacks.
        private func takeActiveTask(
            id: ObjectIdentifier,
            cancellationToken: ResourceCancellationToken
        ) -> (any WKURLSchemeTask)? {
            guard let active = activeSchemeTasks[id],
                  active.cancellationToken === cancellationToken else { return nil }
            activeSchemeTasks.removeValue(forKey: id)
            return cancellationToken.cancelled ? nil : active.task
        }

        private func finish(
            id: ObjectIdentifier,
            cancellationToken: ResourceCancellationToken,
            data: Data,
            mimeType: String
        ) {
            guard let task = takeActiveTask(id: id, cancellationToken: cancellationToken),
                  let url = task.request.url else { return }
            task.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }

        private func finish(
            id: ObjectIdentifier,
            cancellationToken: ResourceCancellationToken,
            error: Error
        ) {
            guard let task = takeActiveTask(id: id, cancellationToken: cancellationToken) else { return }
            task.didFailWithError(error)
        }

        private nonisolated static func readResource(
            at fileURL: URL,
            cancellationToken: ResourceCancellationToken
        ) throws -> Data {
            guard !cancellationToken.cancelled else {
                throw ResourceReadError.cancelled
            }
            let fileDescriptor = Darwin.open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fileDescriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { Darwin.close(fileDescriptor) }

            var fileStatus = stat()
            guard Darwin.fstat(fileDescriptor, &fileStatus) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard (fileStatus.st_mode & S_IFMT) == S_IFREG else {
                throw ResourceReadError.notRegularFile
            }
            guard fileStatus.st_size >= 0,
                  fileStatus.st_size <= off_t(maximumResourceSize) else {
                throw ResourceReadError.tooLarge
            }
            guard !cancellationToken.cancelled else {
                throw ResourceReadError.cancelled
            }

            var data = Data()
            data.reserveCapacity(Int(fileStatus.st_size))
            var buffer = [UInt8](repeating: 0, count: resourceReadChunkSize)
            while true {
                guard !cancellationToken.cancelled else {
                    throw ResourceReadError.cancelled
                }
                let bytesRead = buffer.withUnsafeMutableBytes { buffer in
                    Darwin.read(fileDescriptor, buffer.baseAddress, buffer.count)
                }
                if bytesRead == 0 { return data }
                if bytesRead < 0 {
                    let readError = errno
                    if readError == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: readError) ?? .EIO)
                }
                guard data.count <= maximumResourceSize - bytesRead else {
                    throw ResourceReadError.tooLarge
                }
                data.append(contentsOf: buffer.prefix(bytesRead))
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "scrollPosition":
                guard !isApplyingScroll,
                      let body = message.body as? [String: Any],
                      let fraction = body["fraction"] as? Double else {
                    return
                }
                scrollPosition.update(
                    fraction: CGFloat(fraction),
                    source: source,
                    broadcast: synchronizesScroll
                )
            case "searchHitCount":
                guard let count = message.body as? Int else { return }
                if count != lastReportedHitCount {
                    lastReportedHitCount = count
                    onSearchHitCountChange(count)
                }
            case "mermaidRendered":
                // Mermaid replaces source with SVG asynchronously, which can change
                // the scroll range after navigation and after a theme update.
                applyScrollPositionIfNeeded()
                appliedSearchQuery = nil
                applySearchIfNeeded(
                    query: pendingSearchQuery,
                    isCaseSensitive: pendingSearchIsCaseSensitive,
                    selectedIndex: pendingSelectedSearchHitIndex
                )
            default:
                break
            }
        }

        func applyScrollPositionIfNeeded() {
            guard scrollPosition.activeSource != source else { return }
            guard let webView else { return }
            isApplyingScroll = true
            let fraction = min(max(scrollPosition.fraction, 0), 1)
            let script = """
            (() => {
              const maxY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
              window.scrollTo(0, maxY * \(fraction));
            })();
            """
            webView.evaluateJavaScript(script) { [weak self] _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    self?.isApplyingScroll = false
                }
            }
        }

        func applyThemeIfNeeded(_ theme: MarkdownTheme) {
            guard lastTheme != theme else { return }
            lastTheme = theme
            guard let webView else { return }
            let script = """
            (() => {
              const id = '__markdown_theme_variables__';
              let style = document.getElementById(id);
              if (!style) {
                style = document.createElement('style');
                style.id = id;
                (document.head || document.documentElement).prepend(style);
              }
              style.textContent = '\(theme.escapedCSSVariableRuleForJavaScript)';
              window.__markdownRenderMermaid && window.__markdownRenderMermaid();
            })();
            """
            webView.evaluateJavaScript(script)
        }

        func applySearchIfNeeded(query: String, isCaseSensitive: Bool, selectedIndex: Int) {
            pendingSearchQuery = query
            pendingSearchIsCaseSensitive = isCaseSensitive
            pendingSelectedSearchHitIndex = selectedIndex

            guard hasFinishedInitialLoad, let webView else { return }

            let queryChanged = appliedSearchQuery != query
                || appliedSearchIsCaseSensitive != isCaseSensitive
            let selectionChanged = appliedSelectedSearchHitIndex != selectedIndex

            guard queryChanged || selectionChanged else { return }

            if queryChanged {
                appliedSearchQuery = query
                appliedSearchIsCaseSensitive = isCaseSensitive
                let escapedQuery = MarkdownWebView.escapeForJavaScriptStringLiteral(query)
                let script = "window.__markdownFind && window.__markdownFind.applyHighlights('\(escapedQuery)', \(isCaseSensitive ? "true" : "false"), \(selectedIndex));"
                webView.evaluateJavaScript(script)
                appliedSelectedSearchHitIndex = selectedIndex
            } else if selectionChanged {
                appliedSelectedSearchHitIndex = selectedIndex
                let script = "window.__markdownFind && window.__markdownFind.setSelected(\(selectedIndex));"
                webView.evaluateJavaScript(script)
            }
        }

        func invalidateSearchHighlightCache() {
            appliedSearchQuery = nil
            appliedSearchIsCaseSensitive = nil
            appliedSelectedSearchHitIndex = nil
            hasFinishedInitialLoad = false
            lastReportedHitCount = -1
        }
    }

    private static func escapeForJavaScriptStringLiteral(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "'": result += "\\'"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{2028}": result += "\\u2028"
            case "\u{2029}": result += "\\u2029"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private func loadHTML(in webView: WKWebView, context: Context) {
        let html = buildFullHTML(markdown: markdown, fontSize: fontSize, theme: theme)
        context.coordinator.loadedDocumentSignature = documentSignature(markdown: markdown, fontSize: fontSize)
        context.coordinator.lastApplyToken = scrollApplyToken
        context.coordinator.lastTheme = theme
        let baseURL = sourceFileURL.flatMap(Self.virtualDocumentURL)
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    private func documentSignature(markdown: String, fontSize: Double) -> String {
        "\(fontSize)\u{0}\(markdown)"
    }

    private static func isMarkdownDocument(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mkdn", "mdx"].contains(url.pathExtension.lowercased())
    }

    private static func virtualDocumentURL(for fileURL: URL) -> URL? {
        var components = URLComponents()
        components.scheme = resourceScheme
        components.host = "document"
        components.path = fileURL.resolvingSymlinksInPath().path
        return components.url
    }

    private static let mermaidRuntime: String = {
        guard let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
              let runtime = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing bundled Mermaid runtime")
            return ""
        }

        // Avoid allowing an unexpected literal closing script tag in a third-party
        // asset to terminate the script element that contains it.
        return runtime.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
    }()

    private static let katexStylesheetLink =
        "<link rel=\"stylesheet\" href=\"\(resourceScheme)://\(bundledResourceHost)/\(katexStylesheetName)\">"

    // MARK: - Full HTML document

    private func buildFullHTML(markdown: String, fontSize: Double, theme: MarkdownTheme) -> String {
        let body = MarkdownHTMLRenderer.renderMarkdownDocument(markdown)
        // Raw HTML in documents is sanitized; the policy is a second line of
        // defense that lets only the viewer's own scripts run.
        let nonce = UUID().uuidString
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="script-src 'nonce-\(nonce)' 'unsafe-eval'; object-src 'none'; base-uri 'none'; form-action 'none'">
        <script nonce="\(nonce)">
            (() => {
                let pending = false;

                function maximumScrollY() {
                    return Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                }

                function reportScrollPosition() {
                    const maxY = maximumScrollY();
                    const fraction = maxY === 0 ? 0 : window.scrollY / maxY;
                    window.webkit.messageHandlers.scrollPosition.postMessage({ fraction });
                }

                window.addEventListener("scroll", () => {
                    if (pending) return;
                    pending = true;
                    requestAnimationFrame(() => {
                        pending = false;
                        reportScrollPosition();
                    });
                }, { passive: true });

                window.addEventListener("load", reportScrollPosition);
                window.__markdownContentDidResize = reportScrollPosition;
            })();

            window.__markdownFind = (() => {
                const HIT_CLASS = "markdown-find-hit";
                const CURRENT_CLASS = "markdown-find-current";

                function escapeRegex(value) {
                    const specials = new Set([".", "*", "+", "?", "^", "$", "{", "}", "(", ")", "|", "[", "]", "\\\\"]);
                    return Array.from(value, (character) => specials.has(character) ? "\\\\" + character : character).join("");
                }

                function postHitCount(count) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.searchHitCount) {
                        window.webkit.messageHandlers.searchHitCount.postMessage(count);
                    }
                }

                function clearHighlights() {
                    const marks = document.querySelectorAll("mark." + HIT_CLASS);
                    marks.forEach((mark) => {
                        const parent = mark.parentNode;
                        if (!parent) return;
                        while (mark.firstChild) {
                            parent.insertBefore(mark.firstChild, mark);
                        }
                        parent.removeChild(mark);
                        parent.normalize();
                    });
                }

                function collectTextNodes(root) {
                    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
                        acceptNode(node) {
                            if (!node.nodeValue || !node.nodeValue.length) {
                                return NodeFilter.FILTER_REJECT;
                            }
                            const parent = node.parentNode;
                            if (!parent) return NodeFilter.FILTER_REJECT;
                            const tag = parent.nodeName;
                            // Skip the viewer's own hit markers, not documents' <mark>
                            // (==text==). Mermaid and KaTeX output is generated
                            // layout; KaTeX also repeats each formula as MathML.
                            if (tag === "SCRIPT" || tag === "STYLE"
                                || parent.closest("mark." + HIT_CLASS + ", .mermaid, .katex")) {
                                return NodeFilter.FILTER_REJECT;
                            }
                            return NodeFilter.FILTER_ACCEPT;
                        }
                    });
                    const nodes = [];
                    let current;
                    while ((current = walker.nextNode())) {
                        nodes.push(current);
                    }
                    return nodes;
                }

                function applyHighlights(query, caseSensitive, selectedIndex) {
                    clearHighlights();
                    if (!query) {
                        postHitCount(0);
                        return 0;
                    }
                    const flags = caseSensitive ? "g" : "gi";
                    const regex = new RegExp(escapeRegex(query), flags);
                    const nodes = collectTextNodes(document.body);
                    let count = 0;

                    for (const node of nodes) {
                        const text = node.nodeValue;
                        regex.lastIndex = 0;
                        let lastIndex = 0;
                        const fragments = [];
                        let match;
                        while ((match = regex.exec(text)) !== null) {
                            if (match.index > lastIndex) {
                                fragments.push(document.createTextNode(text.substring(lastIndex, match.index)));
                            }
                            const mark = document.createElement("mark");
                            mark.className = HIT_CLASS;
                            mark.appendChild(document.createTextNode(match[0]));
                            fragments.push(mark);
                            lastIndex = regex.lastIndex;
                            count += 1;
                            if (match.index === regex.lastIndex) {
                                regex.lastIndex += 1;
                            }
                        }
                        if (fragments.length) {
                            if (lastIndex < text.length) {
                                fragments.push(document.createTextNode(text.substring(lastIndex)));
                            }
                            const parent = node.parentNode;
                            for (const fragment of fragments) {
                                parent.insertBefore(fragment, node);
                            }
                            parent.removeChild(node);
                        }
                    }

                    if (count > 0) {
                        setSelected(selectedIndex);
                    }
                    postHitCount(count);
                    return count;
                }

                function setSelected(index) {
                    const marks = document.querySelectorAll("mark." + HIT_CLASS);
                    document.querySelectorAll("mark." + CURRENT_CLASS).forEach((m) => m.classList.remove(CURRENT_CLASS));
                    if (!marks.length) return;
                    const clamped = Math.max(0, Math.min(index, marks.length - 1));
                    const target = marks[clamped];
                    target.classList.add(CURRENT_CLASS);
                    const rect = target.getBoundingClientRect();
                    const viewportHeight = window.innerHeight || document.documentElement.clientHeight;
                    if (rect.top < 80 || rect.bottom > viewportHeight - 80) {
                        target.scrollIntoView({ block: "center", behavior: "auto" });
                    }
                }

                return { applyHighlights, setSelected, clearHighlights };
            })();
        </script>
        \(body.contains("class=\"mermaid\"") ? "<script nonce=\"\(nonce)\">\n\(Self.mermaidRuntime)\n</script>" : "")
        <script nonce="\(nonce)">
            (() => {
                function sourceFor(node) {
                    return node.dataset.mermaidSource || node.textContent || "";
                }

                function resolvedColor(name, fallback) {
                    const probe = document.createElement("span");
                    probe.style.color = "var(" + name + ", " + fallback + ")";
                    probe.style.display = "none";
                    document.body.appendChild(probe);
                    const value = getComputedStyle(probe).color || fallback;
                    probe.remove();
                    return value;
                }

                function themeVariables() {
                    const value = resolvedColor;
                    return {
                        background: value("--md-bg", "#ffffff"),
                        primaryColor: value("--md-code-bg", "#f0f0f3"),
                        primaryTextColor: value("--md-fg", "#222222"),
                        primaryBorderColor: value("--md-border", "#aaaaaa"),
                        lineColor: value("--md-secondary", "#555555"),
                        textColor: value("--md-fg", "#222222")
                    };
                }

                async function renderMermaidNow() {
                    const diagrams = Array.from(document.querySelectorAll(".mermaid"));
                    if (!diagrams.length || !window.mermaid) return;

                    window.mermaid.initialize({
                        startOnLoad: false,
                        securityLevel: "strict",
                        suppressErrorRendering: true,
                        theme: "base",
                        themeVariables: { ...themeVariables(), fontSize: "\(fontSize)px" },
                        flowchart: { useMaxWidth: false }
                    });

                    for (const diagram of diagrams) {
                        const source = sourceFor(diagram);
                        diagram.textContent = source;
                        diagram.removeAttribute("data-processed");
                        try {
                            await window.mermaid.run({ nodes: [diagram] });
                        } catch (error) {
                            diagram.classList.remove("mermaid");
                            diagram.classList.add("mermaid-error");
                            diagram.replaceChildren();
                            const code = document.createElement("code");
                            code.textContent = source;
                            diagram.appendChild(code);
                            console.error("Mermaid diagram could not be rendered", error);
                        }
                    }

                    window.__markdownContentDidResize && window.__markdownContentDidResize();
                    if (window.webkit?.messageHandlers?.mermaidRendered) {
                        window.webkit.messageHandlers.mermaidRendered.postMessage({});
                    }
                }

                let renderChain = Promise.resolve();
                function renderMermaid() {
                    renderChain = renderChain.then(renderMermaidNow, renderMermaidNow);
                    return renderChain;
                }

                window.__markdownRenderMermaid = renderMermaid;
                window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", renderMermaid);
                if (document.readyState === "loading") {
                    document.addEventListener("DOMContentLoaded", renderMermaid, { once: true });
                } else {
                    renderMermaid();
                }
            })();
        </script>
        <style id="__markdown_theme_variables__">
        \(theme.cssVariableRule)
        </style>
        <style>
        \(MarkdownHTMLRenderer.stylesheet(fontSize: fontSize))
        </style>
        \(MarkdownHTMLRenderer.containsMath(body) ? Self.katexStylesheetLink : "")
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

}
