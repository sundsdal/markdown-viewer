// Markdown → HTML for the app's HTML renderer. Bundled into
// Sources/MarkdownViewer/Resources/markdown-renderer.js by build.ts and run in
// JavaScriptCore by MarkdownHTMLRenderer.swift, so it must not touch the DOM.
//
// Contract with Swift:
//   globalThis.MarkdownRenderer.render(markdown, { mathAsText }) -> html
//     mathAsText: write math as its TeX source in <code>, for consumers
//     without KaTeX's stylesheet (rich text copies)
//   globalThis.__markdownHighlight(code, language) -> highlighted, escaped HTML
//     (provided by Swift; optional, falls back to escaped text)

import katexModule from "@vscode/markdown-it-katex";
import { slug } from "github-slugger";
import katex from "katex";
import MarkdownIt from "markdown-it";
import anchor from "markdown-it-anchor";
import deflist from "markdown-it-deflist";
import emojiNames from "markdown-it-emoji/lib/data/full.mjs";
import footnote from "markdown-it-footnote";
import githubAlerts from "markdown-it-github-alerts";
import mark from "markdown-it-mark";
import { escapeAttrValue, FilterXSS, friendlyAttrValue } from "xss";

// CommonJS packages compiled from ESM export their function as `default`.
const katexPlugin =
	typeof katexModule === "function" ? katexModule : katexModule.default;

// MARK: - URL policy

// Links may be relative, http(s) or mailto; images may be relative or http(s).
// `//host` is resolved over HTTPS rather than against the document's scheme.
export function normalizeURL(url) {
	return url.startsWith("//") ? `https:${url}` : url;
}

function decodeCharacterReferences(value) {
	const named = {
		amp: "&",
		quot: '"',
		apos: "'",
		lt: "<",
		gt: ">",
		colon: ":",
		tab: "\t",
		newline: "\n",
	};
	return value.replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z]+);/gi, (match, body) => {
		if (body[0] === "#") {
			const code =
				body[1] === "x" || body[1] === "X"
					? parseInt(body.slice(2), 16)
					: parseInt(body.slice(1), 10);
			try {
				return String.fromCodePoint(code);
			} catch {
				return "";
			}
		}
		return named[body.toLowerCase()] ?? match;
	});
}

export function isPermittedURL(url, isImage) {
	let value = String(url);
	for (let i = 0; i < 4; i++) {
		const decoded = decodeCharacterReferences(value);
		if (decoded === value) break;
		value = decoded;
	}
	// Browsers ignore whitespace and control characters inside a scheme.
	// biome-ignore lint/suspicious/noControlCharactersInRegex: stripping them is the point.
	value = value.replace(/[\u0000-\u0020\u007f-\u009f]/g, "");

	const colon = value.indexOf(":");
	if (colon < 0) return true;
	const prefix = value.slice(0, colon);
	if (/[/?#]/.test(prefix) || !/^[a-z][a-z0-9+.-]*$/i.test(prefix)) return true;

	switch (prefix.toLowerCase()) {
		case "http":
		case "https":
			return true;
		case "mailto":
			return !isImage;
		default:
			return false;
	}
}

// MARK: - Raw HTML sanitizer

const globalAttributes = ["id", "title", "lang", "dir", "align"];
const allowedTags = {
	a: ["href", "name", "rel"],
	abbr: [],
	b: [],
	bdi: [],
	bdo: [],
	big: [],
	blockquote: ["cite"],
	br: [],
	caption: [],
	center: [],
	cite: [],
	code: [],
	col: ["span", "width"],
	colgroup: ["span", "width"],
	dd: [],
	del: ["cite", "datetime"],
	details: ["open"],
	dfn: [],
	div: [],
	dl: [],
	dt: [],
	em: [],
	figcaption: [],
	figure: [],
	h1: [],
	h2: [],
	h3: [],
	h4: [],
	h5: [],
	h6: [],
	hr: [],
	i: [],
	img: ["src", "srcset", "alt", "width", "height", "loading", "sizes"],
	ins: ["cite", "datetime"],
	kbd: [],
	li: ["value"],
	mark: [],
	ol: ["start", "type", "reversed"],
	p: [],
	picture: [],
	pre: [],
	q: ["cite"],
	rp: [],
	rt: [],
	ruby: [],
	s: [],
	samp: [],
	small: [],
	source: ["src", "srcset", "media", "type", "width", "height", "sizes"],
	span: [],
	strike: [],
	strong: [],
	sub: [],
	summary: [],
	sup: [],
	table: [],
	tbody: [],
	td: ["colspan", "rowspan"],
	tfoot: [],
	th: ["colspan", "rowspan", "scope"],
	thead: [],
	time: ["datetime"],
	tr: [],
	tt: [],
	u: [],
	ul: [],
	var: [],
	wbr: [],
	video: [
		"src",
		"poster",
		"controls",
		"width",
		"height",
		"loop",
		"muted",
		"playsinline",
		"preload",
	],
	audio: ["src", "controls", "loop", "muted", "preload"],
	track: ["src", "kind", "srclang", "label", "default"],
};
const whiteList = Object.fromEntries(
	Object.entries(allowedTags).map(([tag, attributes]) => [
		tag,
		[...globalAttributes, ...attributes],
	]),
);
const urlAttributes = new Set(["href", "src", "poster", "cite"]);

// Returns the attribute's HTML, or "" to drop an unsafe URL entirely.
function urlAttribute(tag, name, value) {
	const url = friendlyAttrValue(value).trim();
	const isImage = tag !== "a";
	let safe;
	if (name === "srcset") {
		const candidates = url
			.split(",")
			.map((candidate) => candidate.trim())
			.filter(Boolean);
		safe = candidates.every((candidate) =>
			isPermittedURL(candidate.split(/\s+/)[0], true),
		)
			? candidates.map(normalizeURL).join(", ")
			: null;
	} else {
		safe = isPermittedURL(url, isImage) ? normalizeURL(url) : null;
	}
	return safe === null ? "" : `${name}="${escapeAttrValue(safe)}"`;
}

// Elements whose content must go with them, not just their tags.
const strippedElements =
	/<(script|style|template|noscript|iframe|object|embed|textarea|title|xmp|noembed|noframes)\b[\s\S]*?<\/\1\s*>/gi;

const htmlFilter = new FilterXSS({
	whiteList,
	stripIgnoreTag: true,
	allowCommentTag: false,
	onTagAttr(tag, name, value, isWhiteAttr) {
		if (isWhiteAttr && (urlAttributes.has(name) || name === "srcset")) {
			return urlAttribute(tag, name, value);
		}
		// Ids starting with `__` belong to the viewer's own elements.
		if (name === "id" && friendlyAttrValue(value).trim().startsWith("__")) {
			return "";
		}
		return undefined;
	},
	safeAttrValue(_tag, _name, value) {
		return escapeAttrValue(friendlyAttrValue(value));
	},
});

// Sanitizes one raw-HTML token. markdown-it hands these over as fragments (a
// lone `<span>` or a whole HTML block), so the filter works tag by tag.
export function sanitizeHTML(html) {
	return htmlFilter.process(String(html).replace(strippedElements, ""));
}

// MARK: - Renderer

function escapeHTML(text) {
	return text
		.replace(/&/g, "&amp;")
		.replace(/</g, "&lt;")
		.replace(/>/g, "&gt;")
		.replace(/"/g, "&quot;")
		.replace(/'/g, "&#39;");
}

function highlight(code, language) {
	const highlighter = globalThis.__markdownHighlight;
	return typeof highlighter === "function"
		? String(highlighter(code, language))
		: escapeHTML(code);
}

// `:name:` emoji shortcodes. markdown-it-emoji matches with one regex built
// from every name, which takes seconds per document in JavaScriptCore without
// JIT, so look names up in its table instead.
function emoji(md) {
	const shortcode = /:([a-z0-9_+-]+):/y;
	md.inline.ruler.after("emphasis", "emoji", (state, silent) => {
		if (state.src.charCodeAt(state.pos) !== 0x3a) return false;
		shortcode.lastIndex = state.pos;
		const match = shortcode.exec(state.src);
		if (!match || !Object.hasOwn(emojiNames, match[1])) return false;
		if (!silent) {
			const token = state.push("emoji", "", 0);
			token.content = emojiNames[match[1]];
			token.markup = match[1];
		}
		state.pos += match[0].length;
		return true;
	});
	md.renderer.rules.emoji = (tokens, idx) => tokens[idx].content;
}

// GitHub task lists: `- [ ]` / `- [x]` at the start of a list item's first
// paragraph. Done here rather than with a plugin that emits raw `<input>` HTML,
// which the sanitizer would rightly remove.
function taskLists(md) {
	md.core.ruler.after("inline", "task_lists", (state) => {
		const tokens = state.tokens;
		for (let i = 2; i < tokens.length; i++) {
			const inline = tokens[i];
			if (
				inline.type !== "inline" ||
				tokens[i - 1].type !== "paragraph_open" ||
				tokens[i - 2].type !== "list_item_open"
			) {
				continue;
			}
			const match = /^\[([ xX])\](?=\s|$)/.exec(inline.content);
			const first = inline.children[0];
			if (
				!match ||
				!first ||
				first.type !== "text" ||
				!first.content.startsWith(match[0])
			)
				continue;

			first.content = first.content.slice(match[0].length).replace(/^\s/, "");
			const checkbox = new state.Token("task_checkbox", "input", 0);
			checkbox.meta = { checked: match[1] !== " " };
			inline.children.unshift(checkbox);
			tokens[i - 2].attrJoin("class", "task-list-item");

			for (let j = i - 3; j >= 0; j--) {
				if (
					tokens[j].level === tokens[i - 2].level - 1 &&
					/^(bullet|ordered)_list_open$/.test(tokens[j].type)
				) {
					if (
						!(tokens[j].attrGet("class") ?? "").includes("contains-task-list")
					) {
						tokens[j].attrJoin("class", "contains-task-list");
					}
					break;
				}
			}
		}
	});
	md.renderer.rules.task_checkbox = (tokens, idx) =>
		`<input type="checkbox" class="task-list-item-checkbox" disabled${tokens[idx].meta.checked ? " checked" : ""}> `;
}

const md = new MarkdownIt({
	html: true,
	linkify: true,
	typographer: false,
	breaks: false,
});

md.validateLink = (url) => isPermittedURL(url, false);
const defaultNormalizeLink = md.normalizeLink.bind(md);
md.normalizeLink = (url) => defaultNormalizeLink(normalizeURL(url));

md.use(footnote)
	.use(taskLists)
	.use(githubAlerts)
	.use(deflist)
	.use(emoji)
	.use(mark)
	.use(katexPlugin, {
		katex,
		throwOnError: false,
		strict: "ignore",
		trust: false,
		enableFencedBlocks: true,
	})
	.use(anchor, {
		slugify: (title) => slug(title),
		tabIndex: false,
		failOnNonUnique: false,
	});

// The alerts plugin writes its title without escaping it.
md.renderer.rules.alert_open = (tokens, idx) => {
	const { title, type, icon } = tokens[idx].meta;
	const safeType = String(type).replace(/[^a-z0-9_-]/gi, "");
	return `<div class="markdown-alert markdown-alert-${safeType}"><p class="markdown-alert-title">${icon}${escapeHTML(title)}</p>`;
};

// Images keep the stricter policy: `mailto:` is a link scheme only.
const defaultImage = md.renderer.rules.image;
md.renderer.rules.image = (tokens, idx, options, env, self) => {
	const token = tokens[idx];
	if (!isPermittedURL(token.attrGet("src") ?? "", true)) {
		return escapeHTML(self.renderInlineAsText(token.children, options, env));
	}
	return defaultImage(tokens, idx, options, env, self);
};

// Code fences: Swift highlights them; Mermaid keeps its escaped source so the
// web view can draw a diagram and every other consumer still shows the code.
const katexFence = md.renderer.rules.fence;
md.renderer.rules.fence = (tokens, idx, options, env, self) => {
	const token = tokens[idx];
	const language = token.info
		.trim()
		.split(/[\s{]+/)[0]
		.toLowerCase();
	const code = token.content.endsWith("\n")
		? token.content.slice(0, -1)
		: token.content;
	if (language === "math") {
		if (env.mathAsText) return texBlock(code);
		return katexFence(tokens, idx, options, env, self);
	}
	if (isMermaid(code, language)) {
		// The web view restores this source when Mermaid reports a syntax error.
		const source = escapeHTML(code);
		return `<pre class="mermaid" data-mermaid-source="${source}"><code>${source}</code></pre>\n`;
	}
	const languageClass = language
		? ` class="language-${escapeHTML(language)}"`
		: "";
	return `<pre><code${languageClass}>${highlight(code, language)}</code></pre>\n`;
};
// Unlabeled fences that start with a flowchart directive are Mermaid too.
function isMermaid(code, language) {
	if (language === "mermaid") return true;
	if (language) return false;
	const firstLine = code.split(/\r?\n/, 1)[0].trim().toLowerCase();
	return firstLine.startsWith("flowchart ") || firstLine.startsWith("graph ");
}

md.renderer.rules.code_block = (tokens, idx) => {
	const code = tokens[idx].content.replace(/\n$/, "");
	return `<pre><code>${escapeHTML(code)}</code></pre>\n`;
};

// Raw HTML is allowed for figures, details, sized images and the like, but
// passes through an allowlist first.
md.renderer.rules.html_block = (tokens, idx) =>
	sanitizeHTML(tokens[idx].content);
md.renderer.rules.html_inline = (tokens, idx) =>
	sanitizeHTML(tokens[idx].content);

// KaTeX output needs KaTeX's stylesheet: without it the MathML and HTML
// layers both show, unpositioned. Consumers that cannot load it get the TeX.
function texBlock(tex) {
	return `<pre class="math"><code>${escapeHTML(tex.replace(/\n$/, ""))}</code></pre>\n`;
}
for (const rule of [
	"math_inline",
	"math_inline_block",
	"math_inline_bare_block",
	"math_block",
]) {
	const katexRule = md.renderer.rules[rule];
	md.renderer.rules[rule] = (tokens, idx, options, env, self) => {
		if (!env.mathAsText) return katexRule(tokens, idx, options, env, self);
		const tex = tokens[idx].content;
		return rule === "math_inline"
			? `<code class="math">${escapeHTML(tex)}</code>`
			: texBlock(tex);
	};
}

export function render(markdown, options = {}) {
	return md.render(String(markdown), {
		mathAsText: Boolean(options?.mathAsText),
	});
}

globalThis.MarkdownRenderer = { render, sanitizeHTML, isPermittedURL };
