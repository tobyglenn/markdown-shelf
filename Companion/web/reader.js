"use strict";
// Turns Markdown into a page. The apps call showMarkdown() after the page loads.

/** The file part of a relative address, or "" for anything else. */
function relativePath(address) {
  if (!address || address.startsWith("#") || hasScheme(address)) return "";
  const path = address.split(/[?#]/)[0];
  try { return decodeURIComponent(path); } catch { return path; /* A stray % is part of the name. */ }
}

const hasScheme = (address) => /^([a-z][a-z0-9+.-]*:|\/\/)/i.test(address);

function slug(text, used) {
  const base = text.trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s/g, "-") || "section";
  let name = base;
  for (let n = 1; used.has(name); n++) name = `${base}-${n}`;
  used.add(name);
  return name;
}

/**
 * options.assets: address that relative image paths are appended to.
 * options.links: address that relative link paths are appended to.
 * options.scale: text size multiplier.
 * options.stay: keep the reading position, for a newer version of the same document.
 */
function showMarkdown(text, options = {}) {
  const page = document.getElementById("document");
  const markdown = text.replace(/^\uFEFF/, "").replace(/^---\r?\n[\s\S]*?\r?\n(---|\.\.\.)\r?\n/, "");
  const parser = window.markdownit({ html: true, linkify: true })
    .use(window.markdownitTaskLists).use(window.markdownitFootnote);

  // Styles are removed below, so table alignment moves to an attribute first.
  const html = parser.render(markdown).replace(/(<t[hd]) style="text-align:(left|center|right)"/g, '$1 align="$2"');
  const clean = window.DOMPurify.sanitize(html, {
    RETURN_DOM_FRAGMENT: true,
    FORBID_TAGS: ["style", "form", "button", "textarea", "select", "iframe", "object", "embed", "audio", "video"],
    FORBID_ATTR: ["style", "srcset"],
    ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto|tel|data):|[^a-z]|[a-z+.-]+(?:[^a-z+.\-:]|$))/i,
  });

  for (const image of clean.querySelectorAll("img")) {
    const path = relativePath(image.getAttribute("src"));
    if (path) image.src = (options.assets || "") + encodeURIComponent(path);
    image.loading = "lazy";
    image.addEventListener("error", () => {
      const note = document.createElement("span");
      note.className = "missing";
      note.textContent = image.alt ? `Image not available: ${image.alt}` : "Image not available";
      image.replaceWith(note);
    }, { once: true });
  }
  // The page's own address would swallow a leading "../", so the path travels whole.
  for (const link of clean.querySelectorAll("a[href]")) {
    const path = relativePath(link.getAttribute("href"));
    if (!path) continue;
    link.dataset.original = link.getAttribute("href");
    link.href = (options.links || "") + encodeURIComponent(path);
  }
  for (const input of clean.querySelectorAll("input")) input.disabled = true;
  for (const table of clean.querySelectorAll("table")) {
    const box = document.createElement("div");
    box.className = "table";
    table.replaceWith(box);
    box.append(table);
  }
  const used = new Set();
  for (const heading of clean.querySelectorAll("h1, h2, h3, h4, h5, h6")) heading.id = slug(heading.textContent, used);
  for (const code of clean.querySelectorAll("pre code[class*=language-]")) {
    const language = /language-([\w+#.-]+)/.exec(code.className)?.[1];
    if (window.hljs.getLanguage(language)) window.hljs.highlightElement(code);
  }

  const top = options.stay ? window.scrollY : 0;
  page.replaceChildren(clean);
  setScale(options.scale || 1);
  window.scrollTo(0, top);
  return document.querySelector("h1")?.textContent || "";
}

function setScale(scale) {
  document.documentElement.style.setProperty("--scale", String(scale));
}

/** The rendered document on its own, for sharing as a web page. */
function exportedBody() {
  const copy = document.getElementById("document").cloneNode(true);
  for (const link of copy.querySelectorAll("a[data-original]")) {
    link.setAttribute("href", link.dataset.original);
    delete link.dataset.original;
  }
  return copy.innerHTML;
}

document.addEventListener("click", (event) => {
  const link = event.target.closest("a[href]");
  const target = link?.getAttribute("href") || "";
  if (!target.startsWith("#")) return;
  event.preventDefault();
  let id = target.slice(1);
  try { id = decodeURIComponent(id); } catch { /* Use it as written. */ }
  document.getElementById(id)?.scrollIntoView({ behavior: "smooth" });
});
